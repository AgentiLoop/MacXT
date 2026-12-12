import Bt463RAMDAC
import Foundation
import I860

// MARK: - The board's parts

/// The Intel 28F010 flash EEPROM holding the board ROM: 128 KiB, with just enough of the
/// chip's command set for the ROM's identify, program and erase routines.
struct FlashROM {
    static let bytes = 128 << 10
    private(set) var cells: [UInt8]
    private var command: UInt8 = 0
    private var lastProgrammed = 0

    init(_ image: Data) {
        cells = Array(image.prefix(Self.bytes))
        cells += repeatElement(0, count: Self.bytes - cells.count)
    }

    mutating func forgetCommand() { command = 0 }

    mutating func read(_ cell: Int) -> UInt8 {
        switch command {
        case 0x00: return cells[cell]
        case 0x90: return cell == 0 ? 0x89 : 0xB4                  // Intel, 28F010
        case 0xA0: command = 0; return cells[cell]                 // erase verify
        case 0xC0: command = 0; return cells[lastProgrammed]       // program verify
        default: return 0
        }
    }

    mutating func write(_ value: UInt8, _ cell: Int) {
        if command == 0x40 {
            cells[cell] = value
            lastProgrammed = cell
            command = 0
        } else if command == 0x20 && value == 0x20 {
            cells = Array(repeating: 0xFF, count: Self.bytes)
        } else {
            command = value
        }
    }
}

/// The data path chip: 512 bytes of dither memory, then a handful of registers.
struct DataPathChip {
    static let ditherBytes = 512
    var dither = [UInt8](repeating: 0, count: ditherBytes)
    var registers: [UInt32] = [0, 0, 0, 0, 0xC, 0xC, 0xD, 0xD]
    var displayOffset: UInt32 = 0
    var iicStatus: UInt32 = 0
    var iicPollsWhileBusy = 0

    /// Which of `registers` an offset names; $34C is not one of them.
    private static func slot(_ offset: Int) -> Int? {
        guard (0x340...0x35C).contains(offset), offset & 3 == 0, offset != 0x34C else { return nil }
        return (offset - 0x340) >> 2
    }

    mutating func read(_ offset: Int) -> UInt32 {
        if (0x300...0x33C).contains(offset) && offset & 3 == 0 { return displayOffset }
        if let slot = Self.slot(offset) { return registers[slot] }
        guard offset == 0x360 else { return 0 }
        if iicPollsWhileBusy > 0 { iicPollsWhileBusy -= 1 } else { iicStatus &= 0x7FFF_FFFF }
        return iicStatus
    }

    mutating func write(_ value: UInt32, _ offset: Int) {
        if (0x300...0x33C).contains(offset) && offset & 3 == 0 {
            displayOffset = value
        } else if let slot = Self.slot(offset) {
            registers[slot] = value
        } else if offset == 0x360 || offset == 0x364 {
            iicStatus |= 0x8000_0000            // a byte goes out on the IIC bus
            iicPollsWhileBusy = 10
        }
    }
}

/// The memory controller's registers, reached only by long accesses.
struct MemoryControllerRegisters {
    var csr0: UInt32 = 0x002
    var csr1: UInt32 = 0
    var csr2: UInt32 = 0
    var slotID: UInt32
    var dma = [UInt32](repeating: 0, count: 16)
    var vramControl: UInt32 = 0
    var dramControl: UInt32 = 0

    enum Register { case csr0, csr1, csr2, slotID, dma(Int), vramControl, dramControl }

    @inline(__always)
    static func register(at offset: Int) -> Register? {
        switch offset {
        case 0x0000: return .csr0
        case 0x0010: return .csr1
        case 0x0020: return .csr2
        case 0x0030: return .slotID
        case 0x2000: return .vramControl
        case 0x3000: return .dramControl
        case 0x10D0: return .dma(0xB)
        case 0x1000...0x10F0 where offset & 0xF == 0: return .dma(offset >> 4 & 0xF)
        default: return nil
        }
    }

    /// A long read: the register at `offset`, or 0 where there is none. CSR0 (the ROM's
    /// polling target) is tested first.
    @inline(__always)
    func read(_ offset: Int) -> UInt32 {
        if offset == 0 { return csr0 }
        guard let register = Self.register(at: offset) else { return 0 }
        return self[register]
    }

    subscript(register: Register) -> UInt32 {
        get {
            switch register {
            case .csr0: csr0
            case .csr1: csr1
            case .csr2: csr2
            case .slotID: slotID
            case .dma(let n): dma[n]
            case .vramControl: vramControl
            case .dramControl: dramControl
            }
        }
        set {
            switch register {
            case .csr0: csr0 = newValue
            case .csr1: csr1 = newValue
            case .csr2: csr2 = newValue
            case .slotID: slotID = newValue
            case .dma(let n): dma[n] = newValue
            case .vramControl: vramControl = newValue
            case .dramControl: dramControl = newValue
            }
        }
    }
}

// MARK: - The board

/// The NeXTdimension board as its i860 and its NextBus host see it.
///
/// Every address is taken with its top four bits set, so the i860's own addresses and the
/// host's views of the slot land on the same map. Main and video memory live in a shared
/// `DimensionStorage`: copies of the board see the same bytes but keep their own registers.
public struct DimensionBoard: I860Bus {
    public static let defaultBanks = [16, 16, 0, 0]
    public static let nbicID: UInt32 = 0xC000_0001

    public let screen: ScreenSize
    public let rowPixels: Int
    public let vramBytes: Int

    private let memory: DimensionStorage
    private let bankMasks: [UInt32]
    private var flash: FlashROM
    private var dataPath = DataPathChip()
    private var ramdac = Bt463()
    /// Every change re-derives `interruptRequest`, so the i860 reads its INT pin as a plain
    /// stored value once a cycle.
    private var controller: MemoryControllerRegisters {
        didSet { interruptRequest = controller.csr0 & controller.csr0 << 1 & 0x4A8 != 0 }
    }
    private var nbicStatus: UInt8 = 0
    private var nbicMask: UInt8 = 0

    public private(set) var vramWrites = 0
    public private(set) var activity = 0
    /// Set by any read of CSR0, cleared when a retrace change to it is reported as activity.
    private var csr0Watched = false
    public var resetRequested = false

    public var csr0: UInt32 { controller.csr0 }
    public var vramControl: UInt32 { controller.vramControl }
    public var needsAttention: Bool { resetRequested }
    /// The i860's INT pin: any of the three interrupt flags in CSR0 with its mask bit set.
    public private(set) var interruptRequest = false
    public var hostInterruptPending: Bool { nbicStatus & nbicMask & 0x80 != 0 }
    public var displayEnabled: Bool { vramControl & 1 == 1 }

    public init(rom: Data, slot: Int = 2, banks: [Int] = DimensionBoard.defaultBanks, screen: ScreenSize = .standard) {
        precondition(banks.count == 4 && banks.allSatisfy { [0, 4, 16].contains($0) },
                     "NeXTdimension banks are four of 0, 4 or 16 MiB")
        self.screen = screen
        rowPixels = Self.rowPixels(screen)
        vramBytes = Self.videoMemoryBytes(screen)
        memory = DimensionStorage(vramBytes: vramBytes)
        bankMasks = banks.map { $0 == 0 ? 0 : 0x0300_0000 | (UInt32($0 << 20) - 1) }
        flash = FlashROM(rom)
        controller = MemoryControllerRegisters(slotID: UInt32(slot) | 0x10)
    }

    public mutating func resetRegisters() {
        let kept = controller.slotID
        controller = MemoryControllerRegisters(slotID: kept)
        (nbicStatus, nbicMask) = (0, 0)
        flash.forgetCommand()
        resetRequested = false
    }

    public mutating func displayBlank(_ blank: Bool) {
        setCSR0(blank ? controller.csr0 | 0x180 : controller.csr0 & ~0x100)
    }

    public mutating func videoBlank(_ blank: Bool) {
        setCSR0(blank ? controller.csr0 | 0xC00 : controller.csr0 & ~0x800)
    }

    /// Retrace moves CSR0 behind the i860's back. Reading the controller is not activity, so a
    /// change here is, but only when the guest has looked at CSR0 since the last change: that
    /// wakes a guest asleep polling it and leaves any other sleeper alone.
    private mutating func setCSR0(_ value: UInt32) {
        guard value != controller.csr0 else { return }
        controller.csr0 = value
        if csr0Watched {
            csr0Watched = false
            activity &+= 1
        }
    }

    // MARK: Memory views

    public var ram: [UInt8] { withMainMemory { Array($0) } }
    public var vram: [UInt8] { withVideoMemory { Array($0) } }

    public func withVideoMemory<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: memory.vram, count: vramBytes))
    }

    public func withMainMemory<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeMutableRawBufferPointer(start: memory.ram, count: DimensionStorage.ramBytes))
    }

    public static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8] {
        DimensionStorage.rgba(vram: vram, enabled: enabled, screen: screen)
    }

    // MARK: Address map

    private enum Target {
        case ram(Int), vram(Int), flash(Int), dataPath(Int), ramdac(UInt32), controller(Int), nothing
    }

    @inline(__always)
    private func target(_ address: UInt32) -> Target {
        let board = address | 0xF000_0000
        let page = board >> 24
        switch page {
        case 0xF8...0xFB:
            let mask = bankMasks[Int(page & 3)]
            return mask == 0 ? .nothing : .ram(Int(board & mask))
        case 0xFE:
            return .vram(Int(board) & (vramBytes - 1))
        case 0xFF:
            switch board >> 16 & 0xFF {
            case 0xF0...: return .flash(Int(board >> 2 & 0x1_FFFF))
            case 0x00: return .dataPath(Int(board & 0xFFF))
            case 0x20: return .ramdac(board >> 2 & 3)
            case 0x80: return .controller(Int(board & 0x3FFF))
            default: return .nothing
            }
        default:
            return .nothing
        }
    }

    // MARK: Access, one path for every width

    /// Moves a value of `T`'s width (1, 2 or 4 bytes). Byte-wide devices sit on the top
    /// byte lane: a wider read sees the byte in its top bits, a wider write sends its top byte.
    @inline(__always)
    private mutating func read<T: FixedWidthInteger & UnsignedInteger>(_ address: UInt32, as _: T.Type) -> T {
        let width = MemoryLayout<T>.size, lane = T.bitWidth - 8
        switch target(address) {
        case .ram(let index):
            guard index <= DimensionStorage.ramBytes - width else { return 0 }
            return T(bigEndian: memory.ram.loadUnaligned(fromByteOffset: index, as: T.self))
        case .vram(let index):
            guard index + width <= vramBytes else { return 0 }
            return T(bigEndian: memory.vram.loadUnaligned(fromByteOffset: index, as: T.self))
        case .flash(let cell):
            activity &+= 1
            return T(flash.read(cell)) << lane
        case .dataPath(let offset):
            activity &+= 1
            if offset + width <= DataPathChip.ditherBytes {
                return dataPath.dither[offset..<offset + width].reduce(0) { $0 << 8 | T($1) }
            }
            return T(truncatingIfNeeded: dataPath.read(offset))
        case .ramdac(let register):
            activity &+= 1
            return T(ramdac.readByte(register)) << lane
        case .controller(let offset):
            guard width == 4 else { return 0 }
            if offset == 0 { csr0Watched = true }
            return T(truncatingIfNeeded: controller.read(offset))   // no side effects: not activity
        case .nothing:
            return 0
        }
    }

    @inline(__always)
    private mutating func write<T: FixedWidthInteger & UnsignedInteger>(_ value: T, _ address: UInt32) {
        let width = MemoryLayout<T>.size, top = UInt8(truncatingIfNeeded: value >> (T.bitWidth - 8))
        activity &+= 1
        switch target(address) {
        case .ram(let index):
            guard index <= DimensionStorage.ramBytes - width else { return }
            memory.ram.storeBytes(of: value.bigEndian, toByteOffset: index, as: T.self)
        case .vram(let index):
            guard index + width <= vramBytes else { return }
            memory.vram.storeBytes(of: value.bigEndian, toByteOffset: index, as: T.self)
            vramWrites &+= 1
        case .flash(let cell):
            flash.write(top, cell)
        case .dataPath(let offset):
            if offset + width <= DataPathChip.ditherBytes {
                for byte in 0..<width {
                    dataPath.dither[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - byte)))
                }
            } else {
                dataPath.write(UInt32(value), offset)
            }
        case .ramdac(let register):
            ramdac.writeByte(top, register: register)
        case .controller(let offset):
            guard width == 4, let register = MemoryControllerRegisters.register(at: offset) else { return }
            controlWrite(UInt32(value), register)
        case .nothing:
            break
        }
    }

    private mutating func controlWrite(_ value: UInt32, _ register: MemoryControllerRegisters.Register) {
        switch register {
        case .csr0 where value & 1 != 0:
            resetRequested = true
            controller.csr0 = value & ~1
        case .csr1:
            controller.csr1 = value
            nbicStatus = nbicStatus & 0x7F | UInt8(value & 1) << 7   // board interrupts host
        default:
            controller[register] = value
        }
    }

    // MARK: I860Bus

    public mutating func readByte(at address: UInt32) -> UInt8 { read(address, as: UInt8.self) }
    public mutating func readWord(at address: UInt32) -> UInt16 { read(address, as: UInt16.self) }
    /// CSR0 is what the board ROM polls (about one instruction in three while it waits), so
    /// that read is small enough to inline into the i860's load; everything else calls out.
    @inline(__always)
    public mutating func readLong(at address: UInt32) -> UInt32 {
        guard address | 0xF000_0000 != 0xFF80_0000 else {
            csr0Watched = true
            return controller.csr0
        }
        return readLongElsewhere(address)
    }

    @inline(never)
    private mutating func readLongElsewhere(_ address: UInt32) -> UInt32 { read(address, as: UInt32.self) }
    public mutating func writeByte(_ value: UInt8, at address: UInt32) { write(value, address) }
    public mutating func writeWord(_ value: UInt16, at address: UInt32) { write(value, address) }
    public mutating func writeLong(_ value: UInt32, at address: UInt32) { write(value, address) }

    /// Main and video memory read without side effects, so the i860 may read those pages in
    /// place. Banks are 4 or 16 MiB and video memory a power of two of at least 4 MiB, so
    /// every 4 KB page of them is contiguous here.
    public func plainReadPage(at page: UInt32) -> UnsafeRawPointer? {
        switch target(page) {
        case .ram(let index) where index <= DimensionStorage.ramBytes - 4096:
            return UnsafeRawPointer(memory.ram + index)
        case .vram(let index) where index + 4096 <= vramBytes:
            return UnsafeRawPointer(memory.vram + index)
        default:
            return nil
        }
    }

    /// The i860 fetches boot code a byte an address, straight from the flash cells.
    public mutating func readBootByte(at address: UInt32) -> UInt8 {
        guard case .flash = target(address) else { return 0 }
        return flash.cells[Int(address & 0x1_FFFF)]
    }

    // MARK: NBIC, the slot's bus interface

    public func nbicRead(_ register: UInt32) -> UInt8? {
        switch register & 0x1F {
        case 0..<8: nil                                                     // bus error
        case 0x08: nbicStatus
        case 0x0C: nbicMask
        case let r where r >= 0x10 && r & 3 == 0: UInt8(truncatingIfNeeded: Self.nbicID >> (24 - (r - 0x10) * 2))
        default: 0
        }
    }

    public mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool {
        activity &+= 1
        switch register & 0x1F {
        case 0x0C: nbicMask = value; return true
        case 0x0D...0x0F: return true
        default: return false
        }
    }
}
