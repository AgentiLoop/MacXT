import Darwin
import Foundation

/// MacXT PV block ABI 1. All registers are aligned big-endian 32-bit words.
/// The doorbell completes synchronously; DMA addresses are guest physical RAM only.
final class PVBlockDevice {
    static let base: UInt32 = 0x4000_0000
    static let registerBytes: UInt32 = 64
    static let magic: UInt32 = 0x4D58_4244 // MXBD
    static let maximumTransfer: UInt32 = 65536

    enum Failure: Error { case invalidImage, inUse, system(Int32) }
    enum Status: UInt32 { case ok, invalidCommand, invalidRange, ioError, readOnly }

    private let fd: Int32
    let sectors: UInt32
    let writable: Bool
    private var lba: UInt32 = 0
    private var address: UInt32 = 0
    private var length: UInt32 = 0
    private(set) var status = Status.ok
    private(set) var completed: UInt32 = 0
    private(set) var readBytes: UInt64 = 0
    private(set) var writeBytes: UInt64 = 0
    private(set) var flushes: UInt64 = 0
    private(set) var transfers: UInt64 = 0
    private(set) var largestTransfer: UInt32 = 0
    let rootStatus = RootStatus()

    final class RootStatus: @unchecked Sendable {
        private let lock = NSLock()
        private var confirmed = false
        var isConfirmed: Bool { lock.withLock { confirmed } }
        func set(_ value: Bool) { lock.withLock { confirmed = value } }
    }

    /// `locking: false` only for sharing one image with a SCSI target that already holds
    /// the lock (runtime SSD patch: raw devices use SCSI, the block device uses PV).
    init(url: URL, writable: Bool = true, locking: Bool = true) throws {
        let descriptor = open(url.path, (writable ? O_RDWR : O_RDONLY) | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure.system(errno) }
        var accepted = false
        defer { if !accepted { close(descriptor) } }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
              info.st_size % 512 == 0, info.st_size / 512 <= Int64(Int32.max) else {
            throw Failure.invalidImage
        }
        guard !locking || flock(descriptor, (writable ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            throw Failure.inUse
        }
        fd = descriptor
        sectors = UInt32(info.st_size / 512)
        self.writable = writable
        accepted = true
    }

    deinit { close(fd) }

    func readRegister(_ offset: UInt32) -> UInt32 {
        switch offset {
        case 0: return Self.magic
        case 4: return 1
        case 8: return sectors
        case 12: return 512
        case 16: return Self.maximumTransfer
        case 20: return writable ? 1 : 0
        case 24: return lba
        case 28: return address
        case 32: return length
        case 40: return status.rawValue
        case 44: return completed
        case 48: return UInt32(truncatingIfNeeded: readBytes / 512)
        case 52: return UInt32(truncatingIfNeeded: writeBytes / 512)
        case 56: return UInt32(truncatingIfNeeded: flushes)
        default: return 0
        }
    }

    func writeRegister(_ value: UInt32, at offset: UInt32, ram: inout [UInt8], ramBase: UInt32) {
        switch offset {
        case 24: lba = value
        case 28: address = value
        case 32: length = value
        case 36: execute(value, ram: &ram, ramBase: ramBase)
        default: break
        }
    }

    func reset() {
        lba = 0
        address = 0
        length = 0
        status = .ok
        completed = 0
    }

    private func execute(_ command: UInt32, ram: inout [UInt8], ramBase: UInt32) {
        status = .ok
        completed = 0
        if command == 3 {
            guard writable else { return }
            var result: Int32
            repeat { result = fsync(fd) } while result < 0 && errno == EINTR
            if result == 0 { flushes += 1 } else { status = .ioError }
            return
        }
        guard command == 1 || command == 2 else { status = .invalidCommand; return }
        guard command != 2 || writable else { status = .readOnly; return }
        guard length > 0, length <= Self.maximumTransfer, length % 512 == 0,
              lba < sectors, length / 512 <= sectors - lba,
              address >= ramBase else { status = .invalidRange; return }
        let index = Int(address - ramBase), count = Int(length)
        guard index <= ram.count, count <= ram.count - index else { status = .invalidRange; return }
        let diskOffset = off_t(lba) * 512
        func transfer(_ operation: (Int) -> Int) {
            var done = 0
            while done < count {
                let moved = operation(done)
                if moved < 0 && errno == EINTR { continue }
                guard moved > 0 else { status = .ioError; break }
                done += moved
            }
            completed = UInt32(done)
        }
        if command == 1 {
            ram.withUnsafeMutableBytes { memory in
                transfer { done in
                    pread(fd, memory.baseAddress!.advanced(by: index + done), count - done, diskOffset + off_t(done))
                }
            }
        } else {
            ram.withUnsafeBytes { memory in
                transfer { done in
                    pwrite(fd, memory.baseAddress!.advanced(by: index + done), count - done, diskOffset + off_t(done))
                }
            }
        }
        if command == 1 { readBytes += UInt64(completed) }
        else { writeBytes += UInt64(completed) }
    }
}
