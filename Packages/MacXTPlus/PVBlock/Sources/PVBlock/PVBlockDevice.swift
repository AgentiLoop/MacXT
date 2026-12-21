// MacXT's paravirtual disk: a disk image the guest reads and writes through a block of 32-bit
// registers, one of them a doorbell, with no SCSI in between. Written from this module's
// CLEANROOM_SPEC.md (Part 3).
// Manual: none. The device is MacXT's own and no NeXT machine had it; its register map,
//   commands and status codes ("MacXT PV block ABI 1") are defined in CLEANROOM_SPEC.md 3.2-3.6.
//   The guest's side of the ABI is Guest/PVBlock/pvblock.c and root.c.

import Darwin
import Foundation

/// MacXT PV block ABI 1. All registers are aligned big-endian 32-bit words.
/// The doorbell completes synchronously; DMA addresses are guest physical RAM only.
public final class PVBlockDevice {
    /// Where the machine puts the registers in the guest's address space.
    @inlinable public static var base: UInt32 { 0x4000_0000 }
    @inlinable public static var registerBytes: UInt32 { 64 }
    public static let magic: UInt32 = 0x4D58_4244 // MXBD
    public static let maximumTransfer: UInt32 = 65536

    public enum Failure: Error { case invalidImage, inUse, system(Int32) }
    public enum Status: UInt32 { case ok, invalidCommand, invalidRange, ioError, readOnly }

    private let fd: Int32
    public let sectors: UInt32
    public let writable: Bool
    private var lba: UInt32 = 0
    public private(set) var address: UInt32 = 0
    public private(set) var length: UInt32 = 0
    public private(set) var status = Status.ok
    public private(set) var completed: UInt32 = 0
    public private(set) var readBytes: UInt64 = 0
    public private(set) var writeBytes: UInt64 = 0
    public private(set) var flushes: UInt64 = 0

    /// Given the bytes of every read where they lie in guest memory, once they are there and
    /// before the guest sees them: the machine's guest patches for what comes off a disk.
    /// Only the bytes read into the guest may change; the image is not written.
    public var transformRead: ((UnsafeMutableRawBufferPointer) -> Void)?

    /// `locking: false` only for sharing one image with a SCSI target that already holds
    /// the lock (runtime SSD patch: raw devices use SCSI, the block device uses PV).
    public init(url: URL, writable: Bool = true, locking: Bool = true) throws {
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

    public func readRegister(_ offset: UInt32) -> UInt32 {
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

    /// `ramIndex` maps each guest physical byte to backing RAM; nil keeps the flat map.
    public func writeRegister(_ value: UInt32, at offset: UInt32, ram: inout [UInt8], ramBase: UInt32,
                              ramIndex: ((UInt32) -> Int?)? = nil) {
        switch offset {
        case 24: lba = value
        case 28: address = value
        case 32: length = value
        case 36: execute(value, ram: &ram, ramBase: ramBase, ramIndex: ramIndex)
        default: break
        }
    }

    public func reset() {
        lba = 0
        address = 0
        length = 0
        status = .ok
        completed = 0
    }

    private func execute(_ command: UInt32, ram: inout [UInt8], ramBase: UInt32,
                         ramIndex: ((UInt32) -> Int?)?) {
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
              address >= ramBase, length - 1 <= UInt32.max - address else { status = .invalidRange; return }
        let index = Int(address - ramBase), count = Int(length)
        // Validate every mapped byte before touching the disk or RAM. A transfer may cross
        // populated banks or wrap a mirror, but must never reach an empty bank.
        var indices: [Int] = []
        if let ramIndex {
            indices.reserveCapacity(count)
            for offset in 0..<count {
                guard let mapped = ramIndex(address + UInt32(offset)), ram.indices.contains(mapped) else {
                    status = .invalidRange
                    return
                }
                indices.append(mapped)
            }
        } else {
            guard index <= ram.count, count <= ram.count - index else { status = .invalidRange; return }
        }
        let diskOffset = off_t(lba) * 512
        func transfer(_ memory: UnsafeMutableRawBufferPointer) {
            var done = 0
            while done < count {
                let moved = command == 1
                    ? pread(fd, memory.baseAddress!.advanced(by: done), count - done, diskOffset + off_t(done))
                    : pwrite(fd, memory.baseAddress!.advanced(by: done), count - done, diskOffset + off_t(done))
                if moved < 0 && errno == EINTR { continue }
                guard moved > 0 else { status = .ioError; break }
                done += moved
            }
            completed = UInt32(done)
            if command == 1, done > 0, let transformRead {
                transformRead(UnsafeMutableRawBufferPointer(rebasing: memory[..<done]))
            }
        }
        if ramIndex != nil {
            var bytes = command == 1 ? [UInt8](repeating: 0, count: count) : indices.map { ram[$0] }
            bytes.withUnsafeMutableBytes { transfer($0) }
            if command == 1 {
                for offset in 0..<Int(completed) { ram[indices[offset]] = bytes[offset] }
            }
        } else {
            ram.withUnsafeMutableBytes { memory in
                transfer(UnsafeMutableRawBufferPointer(rebasing: memory[index..<index + count]))
            }
        }
        if command == 1 { readBytes += UInt64(completed) }
        else { writeBytes += UInt64(completed) }
    }
}
