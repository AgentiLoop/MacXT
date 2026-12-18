// Board address map and device state from CLEANROOM_II.md, sections 4.2–4.9.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003) page 3-5 (INT pin)
//   and page 3-7 (CS8 boot ROM); Brooktree Bt463 RAMDAC data sheet. The board map is in no manual
//   the project holds (CLEANROOM_II.md).
import Bt463RAMDAC
import Foundation
import GuestScreen
import I860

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

public struct DimensionBoard: I860Bus {
    public static let defaultBanks = [16, 16, 0, 0]
    public static let nbicID: UInt32 = 0xC000_0001
    public let screen: ScreenSize
    public let rowPixels: Int
    public let vramBytes: Int
    public private(set) var vramWrites = 0
    public private(set) var activity = 0
    public var resetRequested = false
    public var csr0: UInt32 { control[0] }
    public var vramControl: UInt32 { control[20] }
    public var needsAttention: Bool { resetRequested }
    public private(set) var interruptRequest = false
    public var ndIRQ: Bool { status & mask & 0x80 != 0 }
    public var displayEnabled: Bool { vramControl & 1 != 0 }

    private let main: BoardMemory
    private let video: BoardMemory
    private let fitted: [Int]
    private var flash: [UInt8]
    private var flashCommand: UInt8 = 0
    private var programmedCell = 0
    private var control = [UInt32](repeating: 0, count: 22)
    private var watched = false
    private var status: UInt8 = 0
    private var mask: UInt8 = 0
    private var dither = [UInt8](repeating: 0, count: 512)
    private var displayOffset: UInt32 = 0
    private var pathRegisters: [UInt32] = [0, 0, 0, 0, 0xC, 0xC, 0xD, 0xD]
    private var busyReads = 0
    private var dac = Bt463()

    public init(rom: Data, slot: Int = 2, banks: [Int] = DimensionBoard.defaultBanks, screen: ScreenSize = .standard) {
        precondition(banks.count == 4 && banks.allSatisfy { $0 == 0 || $0 == 4 || $0 == 16 },
                     "NeXTdimension banks are four of 0, 4 or 16 MiB")
        self.screen = screen
        rowPixels = Self.rowPixels(screen)
        vramBytes = Self.videoMemoryBytes(screen)
        fitted = banks.map { $0 << 20 }
        main = BoardMemory(count: 64 << 20)
        video = BoardMemory(count: vramBytes)
        flash = Array(rom.prefix(128 << 10))
        flash += repeatElement(0, count: (128 << 10) - flash.count)
        control[0] = 2
        control[3] = UInt32(slot) | 0x10
    }

    public mutating func resetRegisters() {
        let slot = control[3]
        control = [UInt32](repeating: 0, count: 22)
        control[0] = 2
        control[3] = slot
        status = 0
        mask = 0
        flashCommand = 0
        resetRequested = false
        updateInterrupt()
    }

    private mutating func updateInterrupt() {
        interruptRequest = csr0 & (csr0 << 1) & 0x4A8 != 0
    }
    private mutating func retrace(set: UInt32, clear: UInt32) {
        let before = csr0
        control[0] = (before | set) & ~clear
        if watched && before != csr0 {
            activity &+= 1
            watched = false
        }
        updateInterrupt()
    }
    public mutating func displayBlank(_ blank: Bool) {
        retrace(set: blank ? 0x180 : 0, clear: blank ? 0 : 0x100)
    }
    public mutating func videoBlank(_ blank: Bool) {
        retrace(set: blank ? 0xC00 : 0, clear: blank ? 0 : 0x800)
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

    @inline(__always) private func ramIndex(_ address: UInt32) -> Int? {
        let bank = Int(address >> 24 & 3)
        let size = fitted[bank]
        return size == 0 ? nil : (bank << 24) + (Int(address) & (size - 1))
    }
    private func controllerIndex(_ offset: Int) -> Int? {
        switch offset {
        case 0, 0x10, 0x20, 0x30: return offset >> 4
        case 0x1000...0x10F0 where offset & 15 == 0:
            let number = (offset - 0x1000) >> 4
            return 4 + (number == 13 ? 11 : number)
        case 0x2000: return 20
        case 0x3000: return 21
        default: return nil
        }
    }
    private mutating func readPath(_ offset: Int) -> UInt32 {
        switch offset {
        case 0x300...0x33C where offset & 3 == 0: return displayOffset
        case 0x340, 0x344, 0x348, 0x350, 0x354, 0x358, 0x35C:
            return pathRegisters[(offset - 0x340) >> 2]
        case 0x360:
            guard busyReads > 0 else { return 0 }
            busyReads -= 1
            return 0x80000000
        default: return 0
        }
    }
    private mutating func writePath(_ value: UInt32, _ offset: Int) {
        switch offset {
        case 0x300...0x33C where offset & 3 == 0: displayOffset = value
        case 0x340, 0x344, 0x348, 0x350, 0x354, 0x358, 0x35C:
            pathRegisters[(offset - 0x340) >> 2] = value
        case 0x360, 0x364: busyReads = 10
        default: break
        }
    }
    private mutating func readFlash(_ cell: Int) -> UInt8 {
        switch flashCommand {
        case 0: return flash[cell]
        case 0x90: return cell == 0 ? 0x89 : 0xB4
        case 0xA0: flashCommand = 0; return flash[cell]
        case 0xC0: flashCommand = 0; return flash[programmedCell]
        default: return 0
        }
    }
    private mutating func writeFlash(_ value: UInt8, _ cell: Int) {
        if flashCommand == 0x40 {
            flash[cell] = value
            programmedCell = cell
            flashCommand = 0
        } else if flashCommand == 0x20 && value == 0x20 {
            flash = [UInt8](repeating: 255, count: 128 << 10)
        } else {
            flashCommand = value
        }
    }

    @inline(__always) private mutating func read(_ address: UInt32, width: Int) -> UInt32 {
        let address = address | 0xF0000000
        switch address >> 24 {
        case 0xF8...0xFB:
            guard let index = ramIndex(address) else { return 0 }
            return main.read(index, width)
        case 0xFE: return video.read(Int(address) & (vramBytes - 1), width)
        default: break
        }
        if address >= 0xFFF00000 {
            activity &+= 1
            return UInt32(readFlash(Int(address >> 2 & 0x1FFFF))) << ((width - 1) * 8)
        }
        switch address & 0xFFFF0000 {
        case 0xFF000000:
            activity &+= 1
            let offset = Int(address & 0xFFF)
            if offset + width <= 512 {
                var result: UInt32 = 0
                for index in offset..<offset + width { result = result << 8 | UInt32(dither[index]) }
                return result
            }
            return readPath(offset)
        case 0xFF200000:
            activity &+= 1
            return UInt32(dac.readByte(address >> 2 & 3)) << ((width - 1) * 8)
        case 0xFF800000:
            guard width == 4, let index = controllerIndex(Int(address & 0x3FFF)) else { return 0 }
            if index == 0 { watched = true }
            return control[index]
        default: return 0
        }
    }
    @inline(__always) private mutating func write(_ value: UInt32, at address: UInt32, width: Int) {
        activity &+= 1
        let address = address | 0xF0000000
        switch address >> 24 {
        case 0xF8...0xFB:
            if let index = ramIndex(address) { _ = main.write(value, index, width) }
            return
        case 0xFE:
            if video.write(value, Int(address) & (vramBytes - 1), width) { vramWrites &+= 1 }
            return
        default: break
        }
        if address >= 0xFFF00000 {
            writeFlash(UInt8(truncatingIfNeeded: value >> ((width - 1) * 8)), Int(address >> 2 & 0x1FFFF))
            return
        }
        switch address & 0xFFFF0000 {
        case 0xFF000000:
            let offset = Int(address & 0xFFF)
            if offset + width <= 512 {
                for byte in 0..<width { dither[offset + byte] = UInt8(truncatingIfNeeded: value >> ((width - 1 - byte) * 8)) }
            } else { writePath(value, offset) }
        case 0xFF200000:
            dac.writeByte(UInt8(truncatingIfNeeded: value >> ((width - 1) * 8)), register: address >> 2 & 3)
        case 0xFF800000:
            guard width == 4, let index = controllerIndex(Int(address & 0x3FFF)) else { return }
            control[index] = value
            if index == 0 && value & 1 != 0 {
                resetRequested = true
                control[0] &= ~1
            }
            if index == 1 { status = value & 1 != 0 ? status | 0x80 : status & 0x7F }
            updateInterrupt()
        default: break
        }
    }
    public mutating func readByte(at address: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: read(address, width: 1)) }
    public mutating func readWord(at address: UInt32) -> UInt16 { UInt16(truncatingIfNeeded: read(address, width: 2)) }
    @inline(__always) public mutating func longRead(at address: UInt32) -> UInt32 { read(address, width: 4) }
    public mutating func writeByte(_ value: UInt8, at address: UInt32) { write(UInt32(value), at: address, width: 1) }
    public mutating func writeWord(_ value: UInt16, at address: UInt32) { write(UInt32(value), at: address, width: 2) }
    public mutating func writeLong(_ value: UInt32, at address: UInt32) { write(value, at: address, width: 4) }
    public mutating func readBootByte(at address: UInt32) -> UInt8 {
        address | 0xF0000000 >= 0xFFF00000 ? flash[Int(address & 0x1FFFF)] : 0
    }
    public func nbicRead(_ register: UInt32) -> UInt8? {
        let offset = register & 0x1F
        switch offset {
        case 0...7: return nil
        case 8: return status
        case 12: return mask
        case 16, 20, 24, 28: return UInt8(truncatingIfNeeded: Self.nbicID >> ((28 - offset) * 2))
        default: return 0
        }
    }
    public mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool {
        activity &+= 1
        switch register & 0x1F {
        case 12: mask = value; return true
        case 13...15: return true
        default: return false
        }
    }
}
