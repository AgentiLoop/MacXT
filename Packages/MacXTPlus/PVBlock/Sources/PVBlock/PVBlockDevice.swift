// MacXT's paravirtual disk: a disk image the guest reads and writes through a block of 32-bit
// registers, one of them a doorbell, with no SCSI in between. Written from this module's
// CLEANROOM_SPEC.md (Part 3).
// Manual: none. The device is MacXT's own and no NeXT machine had it; its register map,
//   commands and status codes ("MacXT PV block ABI 1") are defined in CLEANROOM_SPEC.md 3.2-3.6.
//   The guest's side of the ABI is Guest/PVBlock/pvblock.c and root.c.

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
    private enum Command: UInt32 { case read = 1, write, flush }

    /// Where a stretch of guest physical addresses lies in the memory handed over, in order and in as
    /// few pieces as it takes; nil if any of it is not there.
    public typealias Map = (_ address: UInt32, _ count: Int) -> [Range<Int>]?

    private let file: ImageFile
    public var sectors: UInt32 { file.sectors }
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
    /// the lock: the disk the guest starts from, whose raw device is SCSI's.
    public init(url: URL, writable: Bool = true, locking: Bool = true) throws {
        file = try ImageFile(url: url, writable: writable, locking: locking)
        self.writable = writable
    }

    /// The guest may not have flushed what it wrote last.
    deinit { if writeBytes > 0 { _ = file.flush() } }

    // MARK: Registers

    public func readRegister(_ offset: UInt32) -> UInt32 {
        switch offset {
        case 0: return Self.magic
        case 4: return 1
        case 8: return sectors
        case 12: return UInt32(ImageFile.sectorBytes)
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

    /// Answers the pieces of `ram` that a read filled. Without a `map`, memory begins at `ramBase`
    /// and lies as the guest sees it.
    @discardableResult
    public func writeRegister(_ value: UInt32, at offset: UInt32, ram: inout [UInt8], ramBase: UInt32, map: Map? = nil) -> [Range<Int>] {
        switch offset {
        case 24: lba = value
        case 28: address = value
        case 32: length = value
        case 36: return execute(value, &ram, ramBase, map)
        default: break
        }
        return []
    }

    public func reset() { (lba, address, length, status, completed) = (0, 0, 0, .ok, 0) }

    // MARK: Commands

    private func execute(_ number: UInt32, _ ram: inout [UInt8], _ ramBase: UInt32, _ map: Map?) -> [Range<Int>] {
        (status, completed) = (.ok, 0)
        switch Command(rawValue: number) {
        case nil:
            status = .invalidCommand
        case .flush:
            guard writable else { break }
            if file.flush() { flushes += 1 } else { status = .ioError }
        case .write where !writable:
            status = .readOnly
        case .read, .write:
            // All of it is looked at before anything moves.
            guard let pieces = pieces(ram.count, ramBase, map) else { status = .invalidRange; break }
            return transfer(pieces, &ram, writing: number == Command.write.rawValue)
        }
        return []
    }

    /// Where in memory the transfer goes; nil if any part of it is not on the disk or not in memory.
    private func pieces(_ size: Int, _ ramBase: UInt32, _ map: Map?) -> [Range<Int>]? {
        let count = Int(length)
        guard count > 0, length <= Self.maximumTransfer, count % ImageFile.sectorBytes == 0,
              lba < sectors, length / UInt32(ImageFile.sectorBytes) <= sectors - lba,
              address >= ramBase, length - 1 <= UInt32.max - address else { return nil }
        if let map { return map(address, count).flatMap { $0.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= size } ? $0 : nil } }
        let start = Int(address - ramBase)
        return start <= size && count <= size - start ? [start..<start + count] : nil
    }

    private func transfer(_ pieces: [Range<Int>], _ ram: inout [UInt8], writing: Bool) -> [Range<Int>] {
        let done = ram.withUnsafeMutableBytes { memory in
            if pieces.count == 1 { return move(UnsafeMutableRawBufferPointer(rebasing: memory[pieces[0]]), writing) }
            // Across banks: through a buffer, for the guest patches want to see it in one piece.
            return withUnsafeTemporaryAllocation(byteCount: Int(length), alignment: 16) { buffer in
                func copy(_ count: Int, _ body: (_ piece: UnsafeMutableRawBufferPointer, _ buffer: UnsafeMutableRawBufferPointer) -> Void) {
                    var at = 0
                    for piece in pieces where at < count {
                        let size = min(piece.count, count - at)
                        body(UnsafeMutableRawBufferPointer(rebasing: memory[piece.lowerBound..<piece.lowerBound + size]),
                             UnsafeMutableRawBufferPointer(rebasing: buffer[at..<at + size]))
                        at += size
                    }
                }
                if writing { copy(buffer.count) { $1.copyMemory(from: UnsafeRawBufferPointer($0)) } }
                let done = move(buffer, writing)
                if !writing { copy(done) { $0.copyMemory(from: UnsafeRawBufferPointer($1)) } }
                return done
            }
        }
        completed = UInt32(done)
        if done < Int(length) { status = .ioError }
        guard !writing else {
            writeBytes += UInt64(done)
            return []
        }
        readBytes += UInt64(done)
        var rest = done
        return pieces.compactMap { piece in
            let size = min(piece.count, rest)
            rest -= size
            return size > 0 ? piece.lowerBound..<piece.lowerBound + size : nil
        }
    }

    private func move(_ memory: UnsafeMutableRawBufferPointer, _ writing: Bool) -> Int {
        let done = file.transfer(memory, sector: lba, writing: writing)
        if !writing, done > 0 { transformRead?(UnsafeMutableRawBufferPointer(rebasing: memory[..<done])) }
        return done
    }
}
