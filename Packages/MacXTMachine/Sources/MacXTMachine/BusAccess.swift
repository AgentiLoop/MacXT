// What answers at an address: ROM, main memory, video memory, the memory-write functions, a
// NeXTdimension, the PV disk or a device. One path for reads and one for writes, whatever the
// width. From CLEANROOM_SPEC.md 3.2.2 to 3.2.4.
// Manual: MC68040UM section 7 (bus operation: a bus of four byte lanes). What lies where is the
//   boards' own (NeXTcube, NeXTstation).

import M68K
import NeXTDMA
import NeXTdimension
import PVBlock

/// A run of addresses backed by a byte array.
struct Span {
    let first: UInt32
    let bytes: UInt32

    /// Where an access `width` bytes wide lies, when all of it is inside.
    @inline(__always) func index(of address: UInt32, width: UInt32) -> Int? {
        let offset = address &- first
        return offset < bytes && bytes - offset >= width ? Int(offset) : nil
    }

    @inline(__always) func holds(_ address: UInt32) -> Bool { address &- first < bytes }
}

/// One, two or four bytes in a byte array as a number, the most significant first. The caller
/// has checked the bounds.
private enum Cells {
    @inline(__always) static func load(_ bytes: [UInt8], _ index: Int, _ width: Int) -> UInt32 {
        bytes.withUnsafeBytes {
            switch width {
            case 1: UInt32($0[index])
            case 2: UInt32(UInt16(bigEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt16.self)))
            default: UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }
        }
    }

    @inline(__always) static func store(_ value: UInt32, _ bytes: inout [UInt8], _ index: Int, _ width: Int) {
        bytes.withUnsafeMutableBytes {
            switch width {
            case 1: $0[index] = UInt8(truncatingIfNeeded: value)
            case 2: $0.storeBytes(of: UInt16(truncatingIfNeeded: value).bigEndian, toByteOffset: index, as: UInt16.self)
            default: $0.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt32.self)
            }
        }
    }
}

// MARK: - The processor's accesses

/// Most accesses are to main memory and are answered here, before anything else is asked. The
/// others go on, `width` a number, to `read` and `write` below.
extension NeXTBus {
    @inline(__always) private mutating func read(_ address: UInt32, _ width: Int) throws -> UInt32 {
        if let index = ramIndex(of: address, width: UInt32(width)) { return Cells.load(ramBytes, index, width) }
        return try readElsewhere(address, width)
    }

    @inline(__always) private mutating func write(_ value: UInt32, _ address: UInt32, _ width: Int) throws {
        guard let index = ramIndex(of: address, width: UInt32(width)) else { return try writeElsewhere(value, address, width) }
        Cells.store(value, &ramBytes, index, width)
        ramPages.wrote(index, width: width)
        memoryWrites &+= 1
    }

    mutating func readByte(at address: UInt32) throws -> UInt8 { UInt8(truncatingIfNeeded: try read(address, 1)) }
    mutating func readWord(at address: UInt32) throws -> UInt16 { UInt16(truncatingIfNeeded: try read(address, 2)) }
    mutating func longRead(at address: UInt32) throws -> UInt32 { try read(address, 4) }
    mutating func writeByte(_ value: UInt8, at address: UInt32) throws { try write(UInt32(value), address, 1) }
    mutating func writeWord(_ value: UInt16, at address: UInt32) throws { try write(UInt32(value), address, 2) }
    mutating func writeLong(_ value: UInt32, at address: UInt32) throws { try write(value, address, 4) }
}

// MARK: - Where an address lies

extension NeXTBus {
    /// What answers at an address, with what it needs to know of it.
    private enum Place {
        /// Main memory's window. An access that gets here lies in an empty bank or across the
        /// edge of one.
        case mainMemory
        case rom(Int)
        case video(Int)
        /// Writes combine with the memory at `target`; reads are not answered.
        case writeFunction(BusMemory.Alias)
        case slot(Dimension, UInt32)
        case pvDisk(PVBlockDevice, UInt32)
        /// The board's devices, and every address nobody else has.
        case device
    }

    // These change nothing. They are `mutating` so that they are reached in place: asked of the
    // bus by value, the compiler copied all 2 KB of it first, at every access to memory, and the
    // whole machine ran at half its speed.

    @inline(__always) mutating func ramIndex(of address: UInt32, width: UInt32) -> Int? {
        guard let offset = mainMemory.index(of: address, width: width) else { return nil }
        return ramBanks.isFull ? offset : ramBanks.index(offset: offset, count: Int(width))
    }

    /// The ROM answers at 0 and at $01000000.
    @inline(__always) mutating func romIndex(of address: UInt32) -> Int? {
        let offset = address & ~0x0100_0000
        return offset < 0x2_0000 ? Int(offset) : nil
    }

    @inline(__always) private mutating func place(of address: UInt32) -> Place {
        // The 16 MiB the board's devices lie in, which hold nothing else.
        if address >> 24 == 0x02 { return .device }
        if videoWindow.holds(address) { return .video(Int(address & videoMask)) }
        if let index = romIndex(of: address) { return .rom(index) }
        if mainMemory.holds(address) { return .mainMemory }
        if let alias = alias(at: address) { return .writeFunction(alias) }
        if let dimension, let slot = DimensionBoard.address(forHost: address) { return .slot(dimension, slot) }
        let offset = address &- PVBlockDevice.base
        if offset < PVBlockDevice.registerBytes, let pvBlock { return .pvDisk(pvBlock, offset) }
        return .device
    }

    @inline(__always) private mutating func alias(at address: UInt32) -> BusMemory.Alias? {
        blendsWrites ? BusMemory.writeFunction(at: address, videoCount: video.count, videoMask: videoMask) : nil
    }
}

// MARK: - Outside main memory

extension NeXTBus {
    @inline(never) private mutating func readElsewhere(_ address: UInt32, _ width: Int) throws -> UInt32 {
        if registerAccessContext != nil { return try traced(address, width, write: nil) { try $0.readElsewhere(address, width) } }
        switch place(of: address) {
        case .device:
            if let answer = try readDevice(address, width) { return answer }
        case .video(let index) where index + width <= video.count: return Cells.load(video, index, width)
        case .rom(let index) where index + width <= rom.count: return Cells.load(rom, index, width)
        case .mainMemory where width == 1: return UInt32(RAMBanks.emptyByte(at: address))
        // Nothing is read through one [assumed]. NeXT's names for these addresses, as NetBSD's
        // cpu.h has them, call each a write function ("w A+B-AB function", NMWF "# of memory
        // write funcs") and say nothing of a read; no document that does was found. No ROM or
        // system was seen to try (the NeXTcube under both systems: none in 600 million
        // instructions, nor with windows moved), and MacXT2, which has no such addresses,
        // answers a bus error.
        case .writeFunction where width == 1: throw NeXTBusError(address: address, write: false)
        case .slot(let board, let slot):
            if let answer = readSlot(board, slot, width) { return answer }
        case .pvDisk(let disk, let offset) where width == 4 && offset % 4 == 0: return try readPVDisk(disk, offset)
        case .pvDisk(let disk, let offset) where width == 1: return try readPVDisk(disk, offset) >> ((3 - offset & 3) * 8) & 0xFF
        default: break
        }
        // Nobody takes it whole: the upper half first, each half with a place of its own.
        let half = width / 2
        let upper = try read(address, half)
        return upper << UInt32(half * 8) | (try read(address &+ UInt32(half), half))
    }

    @inline(never) private mutating func writeElsewhere(_ value: UInt32, _ address: UInt32, _ width: Int) throws {
        if registerAccessContext != nil {
            _ = try traced(address, width, write: value) { try $0.writeElsewhere(value, address, width); return value }
            return
        }
        switch place(of: address) {
        case .device:
            if try writeDevice(value, address, width) { return }
        case .video(let index) where index + width <= video.count:
            if Cells.load(video, index, width) != value {
                Cells.store(value, &video, index, width)
                videoWrites &+= 1
            }
            memoryWrites &+= 1
            return
        case .rom where width == 1: throw MachineError.readOnly(address)
        case .mainMemory where width == 1: return
        case .writeFunction(let alias):
            // A byte whose target is an empty bank is lost.
            if writeThrough(alias, value, address, width) || width == 1 { return }
        case .slot(let board, let slot):
            if writeSlot(board, value, slot, width) { return }
        case .pvDisk(let disk, let offset) where width == 4 && offset % 4 == 0: return try writePVDisk(disk, value, offset)
        case .pvDisk where width == 1:
            _ = try writeDevice(value, address, width)
            return
        default: break
        }
        let half = width / 2
        try write(value >> UInt32(half * 8), address, half)
        try write(value & (1 << UInt32(half * 8) - 1), address &+ UInt32(half), half)
    }

    /// Combines `value` with the memory behind a memory-write function. Answers whether all of
    /// it went to one stretch of memory; if not, nothing was written. Every byte counts as a write.
    private mutating func writeThrough(_ alias: BusMemory.Alias, _ value: UInt32, _ address: UInt32, _ width: Int) -> Bool {
        let reach = UInt32(width - 1)
        guard let last = self.alias(at: address &+ reach), last.function == alias.function,
              last.target == alias.target &+ reach else { return false }
        if let index = ramIndex(of: alias.target, width: UInt32(width)) {
            let old = Cells.load(ramBytes, index, width)
            Cells.store(BusMemory.combined(old: old, new: value, width: width, function: alias.function), &ramBytes, index, width)
            ramPages.wrote(index, width: width)
        } else if videoWindow.holds(alias.target), case let index = Int(alias.target & videoMask), index + width <= video.count {
            let old = Cells.load(video, index, width)
            let new = BusMemory.combined(old: old, new: value, width: width, function: alias.function)
            if old != new {
                Cells.store(new, &video, index, width)
                videoWrites &+= (0..<width).count { (old ^ new) >> UInt32($0 * 8) & 0xFF != 0 }
            }
        } else {
            return false
        }
        memoryWrites &+= width
        return true
    }

    /// Reports one access of the processor's to the board's registers to the diagnostic observer,
    /// at the width it was made, not in the halves it may be carried out in.
    private mutating func traced(_ address: UInt32, _ width: Int, write: UInt32?,
                                 _ access: (inout NeXTBus) throws -> UInt32) throws -> UInt32 {
        let context = registerAccessContext!
        registerAccessContext = nil
        defer { registerAccessContext = context }
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        let result = Result { try access(&self) }
        if (0x0200_0000..<0x0230_0000).contains(device & 0x7FFF_FFFF) {
            let (value, failed) = switch result {
            case .success(let value): (value, false)
            case .failure: (write ?? 0, true)
            }
            registerAccessObserver?(RegisterAccess(address: address, instructionAddress: context.pc,
                instruction: context.instruction, byteCount: width, isWrite: write != nil, value: value, failed: failed))
        }
        return try result.get()
    }
}
