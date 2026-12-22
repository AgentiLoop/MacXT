// The NeXTdimension board as its i860 and its host see it: memory, the registers the guests
// use, the slot's interface chip. Written from this module's CLEANROOM_SPEC.md, Part 3 (3.2 to
// 3.9), whose rules were re-derived in December 2026; Part 6 has the evidence for each.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003) page 3-5 (INT pin)
//   and page 3-7 (CS8: the processor fetches from an 8-bit ROM after reset); NetBSD's bt463reg.h for the
//   Brooktree Bt463 RAMDAC (no data sheet is held); NeXT's NextBus Interface Chip Specification (1990), chapter 4, for the
//   slot's ID, Interrupt and Interrupt Mask registers. No manual held describes the board's own
//   registers: those are what NeXT's ROM (version 43), i860 kernel and 68k driver were measured
//   to read and write, and what the driver's code says of them.
import Bt463RAMDAC
import Foundation
import GuestScreen
import i860Xp

private final class BoardMemory {
    let bytes: UnsafeMutableRawBufferPointer
    init(count: Int) {
        let address = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
        address.initializeMemory(as: UInt8.self, repeating: 0, count: count)
        bytes = UnsafeMutableRawBufferPointer(start: address, count: count)
    }
    deinit { bytes.baseAddress!.deallocate() }

    @inline(__always) func read(_ index: Int, _ width: Int) -> UInt32 {
        guard index + width <= bytes.count else { return 0 }
        switch width {
        case 1: return UInt32(bytes[index])
        case 2: return UInt32(UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt16.self)))
        default: return UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
        }
    }
    @inline(__always) func write(_ value: UInt32, _ index: Int, _ width: Int) -> Bool {
        guard index + width <= bytes.count else { return false }
        switch width {
        case 1: bytes[index] = UInt8(truncatingIfNeeded: value)
        case 2: bytes.storeBytes(of: UInt16(truncatingIfNeeded: value).bigEndian, toByteOffset: index, as: UInt16.self)
        default: bytes.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt32.self)
        }
        return true
    }
}

public struct DimensionBoard: i860XpBus {
    /// Megabytes in each of the four memory banks: 16, or 0 for an empty bank.
    public static let defaultBanks = [16, 16, 0, 0]
    /// What the slot's ID register holds: valid, NeXT's manufacturer number, board 1. NeXT's
    /// driver takes a board with exactly this for a NeXTdimension.
    public static let nbicID: UInt32 = 0xC000_0001
    /// Bits of control register 0.
    enum Control {
        static let resetProcessor: UInt32 = 0x001
        static let hostInterruptEnable: UInt32 = 0x004
        static let hostInterrupt: UInt32 = 0x008
        static let blankInterruptEnable: UInt32 = 0x040
        static let blankInterrupt: UInt32 = 0x080
        static let inBlank: UInt32 = 0x100
    }

    public let slot: Int
    public let screen: ScreenSize
    public let rowPixels: Int
    public let vramBytes: Int
    public private(set) var vramWrites = 0
    /// Counts what the i860 could notice: MacXT's idle detection watches it.
    public private(set) var activity = 0
    public var resetRequested = false
    public private(set) var csr0: UInt32 = 0
    public private(set) var vramControl: UInt32 = 0
    public var needsAttention: Bool { resetRequested }
    /// The i860's INT pin.
    public private(set) var interruptRequest = false
    /// The slot's interrupt line to the host.
    public var ndIRQ: Bool { interruptRequestRegister & 1 != 0 && slotInterruptsEnabled }
    public var displayEnabled: Bool { vramControl & 1 != 0 }

    private let main: BoardMemory
    private let video: BoardMemory
    private let fitted: [Bool]
    private let rom: [UInt8]
    private var scratch = [UInt8](repeating: 0, count: 512)
    private var interruptRequestRegister: UInt32 = 0
    private var slotInterruptsEnabled = false
    private var watched = false
    private var dac = Bt463()

    public init(rom: Data, slot: Int = 2, banks: [Int] = DimensionBoard.defaultBanks, screen: ScreenSize = .standard) {
        precondition(banks.count == 4 && banks.allSatisfy { $0 == 0 || $0 == 16 },
                     "NeXTdimension banks are four of 0 or 16 MiB")
        self.slot = slot
        self.screen = screen
        rowPixels = Self.rowPixels(screen)
        vramBytes = Self.videoMemoryBytes(screen)
        fitted = banks.map { $0 != 0 }
        main = BoardMemory(count: 64 << 20)
        video = BoardMemory(count: vramBytes)
        self.rom = Array(rom.prefix(128 << 10)) + [UInt8](repeating: 0, count: max(0, (128 << 10) - rom.count))
    }

    /// The host's reset: the registers as at power-on. Memory keeps what it holds.
    public mutating func resetRegisters() {
        (csr0, interruptRequestRegister, vramControl) = (0, 0, 0)
        slotInterruptsEnabled = false
        resetRequested = false
        updateInterrupt()
    }

    private mutating func updateInterrupt() {
        let host = Control.hostInterrupt | Control.hostInterruptEnable
        let blank = Control.blankInterrupt | Control.blankInterruptEnable
        interruptRequest = csr0 & host == host || csr0 & blank == blank
    }

    /// The display enters (true) or leaves its vertical blanking.
    public mutating func displayBlank(_ blank: Bool) {
        let before = csr0
        if blank { csr0 |= Control.inBlank | Control.blankInterrupt } else { csr0 &= ~Control.inBlank }
        if watched && before != csr0 {
            activity &+= 1
            watched = false
        }
        updateInterrupt()
    }

    public var ram: [UInt8] { Array(main.bytes) }
    public var vram: [UInt8] { Array(video.bytes) }
    public func withVideoMemory<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(video.bytes))
    }
    public func withMainMemory<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R {
        try body(main.bytes)
    }
    public static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8] {
        let pixels = screen.width * screen.height
        guard pixels > 0 else { return [] }
        var result = [UInt8](repeating: 0, count: pixels * 4)
        if enabled {
            let stride = rowPixels(screen) * 4
            for row in 0..<screen.height {
                let source = row * stride
                let target = row * screen.width * 4
                result.replaceSubrange(target..<target + screen.width * 4, with: vram[source..<source + screen.width * 4])
            }
        }
        for alpha in Swift.stride(from: 3, to: result.count, by: 4) { result[alpha] = 255 }
        return result
    }

    // MARK: The address map

    /// The board's 28-bit address for one of the processor's: its own space at $Fxxxxxxx, and
    /// the same devices where its slot lies on the NextBus. Other slots are not reached.
    @inline(__always) private func boardAddress(_ address: UInt32) -> UInt32? {
        let space = address >> 28
        return space == 0xF || space == UInt32(slot) ? address | 0xF000_0000 : nil
    }

    @inline(__always) private mutating func read(_ address: UInt32, width: Int) -> UInt32 {
        guard let address = boardAddress(address) else { return 0 }
        switch address >> 24 {
        case 0xF8...0xFB:
            // Four banks of 16 MiB; an empty one reads 0.
            return fitted[Int(address >> 24 & 3)] ? main.read(Int(address & 0x03FF_FFFF), width) : 0
        case 0xFE:
            // Video memory, again and again through its 16 MiB.
            return video.read(Int(address & 0x00FF_FFFF) & (vramBytes - 1), width)
        case 0xFF: return readDevice(address & 0x00FF_FFFF, width)
        default: return 0
        }
    }

    @inline(__always) private mutating func write(_ value: UInt32, at address: UInt32, width: Int) {
        guard let address = boardAddress(address) else { return }
        activity &+= 1
        switch address >> 24 {
        case 0xF8...0xFB:
            if fitted[Int(address >> 24 & 3)] { _ = main.write(value, Int(address & 0x03FF_FFFF), width) }
        case 0xFE:
            if video.write(value, Int(address & 0x00FF_FFFF) & (vramBytes - 1), width) { vramWrites &+= 1 }
        case 0xFF: writeDevice(value, address & 0x00FF_FFFF, width)
        default: break
        }
    }

    // MARK: Devices, at $FFxxxxxx

    private mutating func readDevice(_ offset: UInt32, _ width: Int) -> UInt32 {
        switch offset {
        case 0x00_0000..<0x00_0200:
            // 512 bytes of memory: the ROM's stack until it has tested the banks.
            activity &+= 1
            let first = Int(offset)
            guard first + width <= scratch.count else { return 0 }
            return scratch[first..<first + width].reduce(0) { $0 << 8 | UInt32($1) }
        case 0x20_0000, 0x20_0004, 0x20_0008, 0x20_000C:
            // The RAMDAC's four registers, each the byte at its address.
            activity &+= 1
            return UInt32(dac.readByte(offset >> 2 & 3)) << UInt32((width - 1) * 8)
        case 0x80_0000 where width == 4:
            watched = true
            return csr0
        case 0x80_0010 where width == 4: return interruptRequestRegister
        case 0x80_0030 where width == 4:
            // Memory controller step 1, and the slot.
            return 0x10 | UInt32(slot)
        case 0x80_2000 where width == 4: return vramControl
        default:
            // Among what reads 0: the data path's status at $000360 (never busy), $400000.
            if offset < 0x80_0000 { activity &+= 1 }
            return 0
        }
    }

    private mutating func writeDevice(_ value: UInt32, _ offset: UInt32, _ width: Int) {
        switch offset {
        case 0x00_0000..<0x00_0200:
            let first = Int(offset)
            guard first + width <= scratch.count else { return }
            for index in 0..<width { scratch[first + index] = UInt8(truncatingIfNeeded: value >> UInt32((width - 1 - index) * 8)) }
        case 0x20_0000, 0x20_0004, 0x20_0008, 0x20_000C:
            dac.writeByte(UInt8(truncatingIfNeeded: value >> UInt32((width - 1) * 8)), register: offset >> 2 & 3)
        case 0x80_0000 where width == 4:
            // Writing the reset bit restarts the i860; the bit does not stay.
            if value & Control.resetProcessor != 0 { resetRequested = true }
            csr0 = value & ~Control.resetProcessor
            updateInterrupt()
        case 0x80_0010 where width == 4: interruptRequestRegister = value
        case 0x80_2000 where width == 4: vramControl = value
        default: break      // the data path at $000300-$00036F, $801000, $803000: taken, not kept
        }
    }

    public mutating func readByte(at address: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: read(address, width: 1)) }
    public mutating func readWord(at address: UInt32) -> UInt16 { UInt16(truncatingIfNeeded: read(address, width: 2)) }
    @inline(__always) public mutating func longRead(at address: UInt32) -> UInt32 { read(address, width: 4) }
    public mutating func writeByte(_ value: UInt8, at address: UInt32) { write(UInt32(value), at: address, width: 1) }
    public mutating func writeWord(_ value: UInt16, at address: UInt32) { write(UInt32(value), at: address, width: 2) }
    public mutating func writeLong(_ value: UInt32, at address: UInt32) { write(value, at: address, width: 4) }

    /// The ROM, 128 KiB, a byte at a time: the i860 fetches from it from reset until it turns
    /// CS8 off. Nothing else reads it.
    public mutating func readBootByte(at address: UInt32) -> UInt8 {
        address | 0xF000_0000 >= 0xFFF0_0000 ? rom[Int(address & 0x1FFFF)] : 0
    }

    // MARK: The slot's interface chip, as the host reads it a byte at a time

    /// The last 24 bytes of the slot's space: the Interrupt register at $E8, the Interrupt Mask
    /// register at $EC, and the ID register a byte to a long word from $F0, most significant
    /// first. Each is the first byte of its long word; the other three read 0.
    public func nbicRead(_ register: UInt32) -> UInt8 {
        switch register & 0x1F {
        case 0x08: return interruptRequestRegister & 1 != 0 ? 0x80 : 0
        case 0x0C: return slotInterruptsEnabled ? 0x80 : 0
        case 0x10: return UInt8(truncatingIfNeeded: Self.nbicID >> 24)
        case 0x14: return UInt8(truncatingIfNeeded: Self.nbicID >> 16)
        case 0x18: return UInt8(truncatingIfNeeded: Self.nbicID >> 8)
        case 0x1C: return UInt8(truncatingIfNeeded: Self.nbicID)
        default: return 0
        }
    }
    /// Only the mask can be written.
    public mutating func nbicWrite(_ value: UInt8, _ register: UInt32) {
        activity &+= 1
        if register & 0x1F == 0x0C { slotInterruptsEnabled = value & 0x80 != 0 }
    }
}
