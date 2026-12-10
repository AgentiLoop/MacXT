import Foundation
import I860

/// A NeXTdimension board's main memory (four banks 16 MiB apart, whatever is in them)
/// and its video memory: two blocks, allocated once and addressed directly, as these
/// are read and written for nearly every instruction the board's processor executes.
final class DimensionMemory: @unchecked Sendable {
    static let ramBytes = 64 << 20
    /// 4 MiB on NeXT's board; more for a bigger screen (`DimensionBoard.videoMemoryBytes`).
    let vramBytes: Int
    let ram: UnsafeMutableRawPointer
    let vram: UnsafeMutableRawPointer

    init(vramBytes: Int) {
        self.vramBytes = vramBytes
        // Zero, and no page of it is taken from the Mac before the guest writes to it.
        guard let ram = calloc(Self.ramBytes, 1) else {
            fatalError("Cannot allocate NeXTdimension RAM")
        }
        guard let vram = calloc(vramBytes, 1) else {
            free(ram)
            fatalError("Cannot allocate NeXTdimension video memory")
        }
        self.ram = ram
        self.vram = vram
    }

    deinit {
        free(ram)
        free(vram)
    }
}

/// The NeXTdimension board's memory and devices, as both its own i860 and the 68k host
/// see them. Addresses are the board's own, with the top four bits set: the i860's
/// addresses and the host's board space ($2xxxxxxx for slot 2) both select within
/// $F0000000–$FFFFFFFF, and the host's slot space ($F2xxxxxx) within the last 16 MiB.
///
///     $F8000000  main memory, four banks of up to 16 MiB
///     $FE000000  4 MiB of video memory, 32 bits a pixel (repeats through $FEFFFFFF)
///     $FF000000  512 bytes of dither memory, and the data path registers from $FF000300
///     $FF200000  Bt463 RAMDAC, a register every four bytes
///     $FF400000  a register block that reads zero (memory controller step 1)
///     $FF800000  memory controller: CSR0–2, slot ID, video DMA, VRAM and DRAM setup
///     $FFF00000  128 KiB flash EEPROM, a byte every four (every byte in CS8 mode)
///
/// No NeXT manual for the NeXTdimension is held by this project, so what is modelled is
/// what the board's own ROM and NeXTSTEP's NDserver exercise, with the i860 and the Intel
/// 28F010 flash answering from their manufacturers' manuals. The video input and output
/// chips behind the data path's IIC bus, the JPEG path and video DMA are not modelled:
/// their registers store what is written.
///
/// Main and video memory are a `DimensionMemory`, which a copy of the board shares.
struct DimensionBoard: I860Bus {
    /// Megabytes in each of the four main memory banks: 4 or 16, or 0 for an empty one.
    static let defaultBanks = [16, 16, 0, 0]
    /// The board's screen: NeXT's 1120 by 832, or a bigger one, which takes more video
    /// memory and changes in NeXT's software (ScreenSize.swift).
    let screen: ScreenSize
    /// Pixels in a row of video memory, of which the screen's width are shown.
    let rowPixels: Int
    /// Bytes of video memory, a power of two.
    let vramBytes: Int

    private let memory: DimensionMemory
    // Where its two blocks are, kept here so that an access has no reference to follow.
    private let ramBase: UnsafeMutableRawPointer
    private let vramBase: UnsafeMutableRawPointer
    /// A copy of main memory, with its four banks 16 MiB apart.
    var ram: [UInt8] { Array(UnsafeRawBufferPointer(start: ramBase, count: DimensionMemory.ramBytes)) }
    /// A copy of video memory.
    var vram: [UInt8] { Array(UnsafeRawBufferPointer(start: vramBase, count: vramBytes)) }
    /// Video memory where it is, for as long as `body` runs.
    func withVideoMemory<Result>(_ body: (UnsafeRawBufferPointer) throws -> Result) rethrows -> Result {
        try body(UnsafeRawBufferPointer(start: vramBase, count: vramBytes))
    }
    /// Main memory where it is, for as long as `body` runs.
    func withMainMemory<Result>(_ body: (UnsafeMutableRawBufferPointer) throws -> Result) rethrows -> Result {
        try body(UnsafeMutableRawBufferPointer(start: ramBase, count: DimensionMemory.ramBytes))
    }
    private var rom: [UInt8]
    private var dither = [UInt8](repeating: 0, count: 512)
    // Address mask of each bank within main memory, which keeps the banks 16 MiB apart.
    private let bankMask: (UInt32, UInt32, UInt32, UInt32)
    /// Counts the writes to video memory, by either processor.
    private(set) var vramWrites = 0
    /// Counts everything that can change what a later read returns: every write, and
    /// every read of a device (not of main or video memory). See `Dimension.run`.
    private(set) var activity = 0

    // Memory controller (MC).
    private static let csr0Reset: UInt32 = 0x001, csr0CS8: UInt32 = 0x002
    private static let csr0VBLInterrupt: UInt32 = 0x080, csr0VBlank: UInt32 = 0x100
    private static let csr0VideoInterrupt: UInt32 = 0x400, csr0VideoBlank: UInt32 = 0x800
    // i860, bus error, display retrace and video retrace: each a mask bit below its flag.
    private static let csr0Interrupts: UInt32 = 0x4A8
    private(set) var csr0: UInt32 = DimensionBoard.csr0CS8
    private var csr1: UInt32 = 0
    private var csr2: UInt32 = 0
    private var slotID: UInt32
    // DMA CSR and the fifteen DMA registers after it, $FF801000–$FF8010F0.
    private var dma = [UInt32](repeating: 0, count: 16)
    private(set) var vramControl: UInt32 = 0
    private var dramControl: UInt32 = 0

    // Data path (DP).
    private var dataPath = [UInt32](repeating: 0, count: 8) // CSR, alpha, DMA, -, CPU x/y, DMA x/y
    private var displayOffset: UInt32 = 0
    private var iicStatus: UInt32 = 0
    private var iicBusy = 0

    private var ramdac = Bt463()

    // Flash EEPROM, an Intel 28F010.
    private var romCommand: UInt8 = 0
    private var romLastAddress = 0

    // The board's NBIC: the slot's interrupt status and mask, bit 7 of each.
    private var nbicStatus: UInt8 = 0
    private var nbicMask: UInt8 = 0

    /// Set when CSR0's reset bit is written; the machine resets the i860 and clears it.
    var resetRequested = false
    var needsAttention: Bool { resetRequested }

    /// The i860's INT pin: any interrupt flag in CSR0 whose mask bit is set.
    var interruptRequest: Bool { csr0 & (csr0 << 1) & Self.csr0Interrupts != 0 }
    /// The slot's interrupt to the host: raised by the i860 through CSR1, masked by the
    /// board's NBIC.
    var hostInterrupt: Bool { nbicStatus & nbicMask & 0x80 != 0 }
    /// False while the board blanks its display (bit 0 of the VRAM control register).
    var displayEnabled: Bool { vramControl & 1 != 0 }

    /// `rom` is the board's 128 KiB EEPROM image; it is copied, and what the guest
    /// writes to the flash memory stays in that copy.
    init(rom: Data, slot: Int = 2, banks: [Int] = DimensionBoard.defaultBanks, screen: ScreenSize = .standard) {
        precondition(banks.count == 4 && banks.allSatisfy { [0, 4, 16].contains($0) })
        self.rom = Array(rom.prefix(128 * 1024)) + [UInt8](repeating: 0, count: max(0, 128 * 1024 - rom.count))
        self.screen = screen
        rowPixels = Self.rowPixels(screen)
        vramBytes = Self.videoMemoryBytes(screen)
        memory = DimensionMemory(vramBytes: vramBytes)
        ramBase = memory.ram
        vramBase = memory.vram
        let masks = banks.map { $0 == 0 ? UInt32(0) : 0x0300_0000 | (UInt32($0 << 20) - 1) }
        bankMask = (masks[0], masks[1], masks[2], masks[3])
        slotID = UInt32(slot) | 1 << 4 // memory controller step 1
        dataPath[4] = 0xC; dataPath[5] = 0xC; dataPath[6] = 0xD; dataPath[7] = 0xD
    }

    mutating func resetRegisters() {
        csr0 = Self.csr0CS8
        csr1 = 0
        csr2 = 0
        dma = [UInt32](repeating: 0, count: 16)
        vramControl = 0
        dramControl = 0
        nbicStatus = 0
        nbicMask = 0
        romCommand = 0
        resetRequested = false
    }

    // MARK: Retrace

    /// The display's vertical blanking begins or ends; its beginning raises an interrupt.
    mutating func displayBlank(_ blank: Bool) {
        if blank { csr0 |= Self.csr0VBLInterrupt | Self.csr0VBlank } else { csr0 &= ~Self.csr0VBlank }
    }

    /// The same for the video output.
    mutating func videoBlank(_ blank: Bool) {
        if blank { csr0 |= Self.csr0VideoInterrupt | Self.csr0VideoBlank } else { csr0 &= ~Self.csr0VideoBlank }
    }

    // MARK: Memory

    private enum Region { case ram(Int), empty, vram(Int), rom, dataPath, ramdac, controller, unmapped }

    @inline(__always) private func mask(ofBank bank: Int) -> UInt32 {
        withUnsafeBytes(of: bankMask) { $0.load(fromByteOffset: (bank & 3) &* 4, as: UInt32.self) }
    }

    @inline(__always) private func region(_ address: UInt32) -> Region {
        let address = address | 0xF000_0000
        switch address >> 24 {
        case 0xF8...0xFB:
            let mask = mask(ofBank: Int(address >> 24))
            return mask == 0 ? .empty : .ram(Int(address & mask))
        case 0xFE: return .vram(Int(address) & (vramBytes - 1))
        case 0xFF:
            switch address >> 16 & 0xFF {
            case 0xF0...0xFF: return .rom
            case 0x00: return .dataPath
            case 0x20: return .ramdac
            case 0x80: return .controller
            default: return .unmapped // including the zero-reading block at $FF400000
            }
        default: return .unmapped
        }
    }

    // Nearly every access is to main memory or to video memory. Those take the short
    // way below; everything else, and the last bytes of a block that a word or a long
    // would run over, goes the long way through `region`.

    /// Where in main memory `address` is, if it is in a bank that has memory and
    /// `size` bytes fit there.
    @inline(__always) private func ramOffset(_ address: UInt32, size: Int) -> Int? {
        guard address & 0x0C00_0000 == 0x0800_0000 else { return nil } // $x8000000–$xBFFFFFF
        let mask = mask(ofBank: Int(address >> 24))
        let offset = Int(address & mask)
        return mask != 0 && offset <= DimensionMemory.ramBytes - size ? offset : nil
    }

    /// The same for video memory.
    @inline(__always) private func vramOffset(_ address: UInt32, size: Int) -> Int? {
        guard address & 0x0F00_0000 == 0x0E00_0000 else { return nil } // $xE000000–$xEFFFFFF
        let offset = Int(address) & (vramBytes - 1)
        return offset <= vramBytes - size ? offset : nil
    }

    @inline(__always) mutating func readByte(at address: UInt32) -> UInt8 {
        if let offset = ramOffset(address, size: 1) { return ramBase.load(fromByteOffset: offset, as: UInt8.self) }
        return readByteElsewhere(at: address)
    }

    @inline(__always) mutating func readWord(at address: UInt32) -> UInt16 {
        if let offset = ramOffset(address, size: 2) {
            return UInt16(bigEndian: ramBase.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
        return readWordElsewhere(at: address)
    }

    @inline(__always) mutating func readLong(at address: UInt32) -> UInt32 {
        if let offset = ramOffset(address, size: 4) {
            return UInt32(bigEndian: ramBase.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        if let offset = vramOffset(address, size: 4) {
            return UInt32(bigEndian: vramBase.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        return readLongElsewhere(at: address)
    }

    @inline(__always) mutating func writeByte(_ value: UInt8, at address: UInt32) {
        if let offset = ramOffset(address, size: 1) {
            activity &+= 1
            return ramBase.storeBytes(of: value, toByteOffset: offset, as: UInt8.self)
        }
        writeByteElsewhere(value, at: address)
    }

    @inline(__always) mutating func writeWord(_ value: UInt16, at address: UInt32) {
        if let offset = ramOffset(address, size: 2) {
            activity &+= 1
            return ramBase.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt16.self)
        }
        writeWordElsewhere(value, at: address)
    }

    @inline(__always) mutating func writeLong(_ value: UInt32, at address: UInt32) {
        if let offset = ramOffset(address, size: 4) {
            activity &+= 1
            return ramBase.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt32.self)
        }
        if let offset = vramOffset(address, size: 4) {
            activity &+= 1
            vramWrites &+= 1
            return vramBase.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt32.self)
        }
        writeLongElsewhere(value, at: address)
    }

    private mutating func readByteElsewhere(at address: UInt32) -> UInt8 {
        switch region(address) {
        case .ram(let index): return ramBase.load(fromByteOffset: index, as: UInt8.self)
        case .vram(let index): return vramBase.load(fromByteOffset: index, as: UInt8.self)
        case .rom:
            activity &+= 1
            return romRead(Int(address >> 2) & 0x1FFFF)
        case .dataPath:
            activity &+= 1
            let offset = Int(address & 0xFFF)
            return offset < 512 ? dither[offset] : UInt8(truncatingIfNeeded: dataPathRead(offset))
        case .ramdac:
            activity &+= 1
            return ramdac.readByte(address >> 2 & 3)
        default: return 0 // the memory controller answers long accesses only
        }
    }

    private mutating func readWordElsewhere(at address: UInt32) -> UInt16 {
        switch region(address) {
        // A word or a long that would run over the end of a block reads as zero.
        case .vram(let index) where index + 1 < vramBytes:
            return UInt16(bigEndian: vramBase.loadUnaligned(fromByteOffset: index, as: UInt16.self))
        case .rom:
            activity &+= 1
            return UInt16(romRead(Int(address >> 2) & 0x1FFFF)) << 8 // the ROM drives the top byte lane
        case .dataPath:
            activity &+= 1
            let offset = Int(address & 0xFFF)
            return offset < 511 ? UInt16(dither[offset]) << 8 | UInt16(dither[offset + 1])
                : UInt16(truncatingIfNeeded: dataPathRead(offset))
        case .ramdac:
            activity &+= 1
            return UInt16(ramdac.readByte(address >> 2 & 3)) << 8
        default: return 0
        }
    }

    private mutating func readLongElsewhere(at address: UInt32) -> UInt32 {
        switch region(address) {
        case .rom:
            activity &+= 1
            return UInt32(romRead(Int(address >> 2) & 0x1FFFF)) << 24
        case .dataPath:
            activity &+= 1
            let offset = Int(address & 0xFFF)
            return offset < 509 ? dither.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
                : dataPathRead(offset)
        case .ramdac:
            activity &+= 1
            return UInt32(ramdac.readByte(address >> 2 & 3)) << 24
        case .controller:
            activity &+= 1
            return controllerRead(address & 0x3FFF)
        default: return 0
        }
    }

    private mutating func writeByteElsewhere(_ value: UInt8, at address: UInt32) {
        activity &+= 1
        switch region(address) {
        case .vram(let index):
            vramBase.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
            vramWrites &+= 1
        case .rom: romWrite(value, Int(address >> 2) & 0x1FFFF)
        case .dataPath:
            let offset = Int(address & 0xFFF)
            if offset < 512 { dither[offset] = value } else { dataPathWrite(UInt32(value), offset) }
        case .ramdac: ramdac.writeByte(value, register: address >> 2 & 3)
        default: break
        }
    }

    private mutating func writeWordElsewhere(_ value: UInt16, at address: UInt32) {
        activity &+= 1
        switch region(address) {
        // A word or a long that would run over the end of a block is not stored.
        case .vram(let index) where index + 1 < vramBytes:
            vramBase.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt16.self)
            vramWrites &+= 1
        case .rom: romWrite(UInt8(value >> 8), Int(address >> 2) & 0x1FFFF)
        case .dataPath:
            let offset = Int(address & 0xFFF)
            if offset < 511 {
                dither[offset] = UInt8(value >> 8)
                dither[offset + 1] = UInt8(truncatingIfNeeded: value)
            } else {
                dataPathWrite(UInt32(value), offset)
            }
        case .ramdac: ramdac.writeByte(UInt8(value >> 8), register: address >> 2 & 3)
        default: break
        }
    }

    private mutating func writeLongElsewhere(_ value: UInt32, at address: UInt32) {
        activity &+= 1
        switch region(address) {
        case .rom: romWrite(UInt8(value >> 24), Int(address >> 2) & 0x1FFFF)
        case .dataPath:
            let offset = Int(address & 0xFFF)
            if offset < 509 {
                dither.withUnsafeMutableBytes { $0.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt32.self) }
            } else {
                dataPathWrite(value, offset)
            }
        case .ramdac: ramdac.writeByte(UInt8(value >> 24), register: address >> 2 & 3)
        case .controller: controllerWrite(value, address & 0x3FFF)
        default: break
        }
    }

    /// In CS8 mode the i860 fetches its boot code a ROM byte per address.
    mutating func readBootByte(at address: UInt32) -> UInt8 {
        if case .rom = region(address) { return rom[Int(address) & 0x1FFFF] }
        return 0
    }


    // MARK: Memory controller

    private func controllerRead(_ offset: UInt32) -> UInt32 {
        switch offset {
        case 0x0000: return csr0
        case 0x0010: return csr1
        case 0x0020: return csr2
        case 0x0030: return slotID
        case 0x1000...0x10F0 where offset & 0xF == 0: return dma[Self.dmaRegister(offset)]
        case 0x2000: return vramControl
        case 0x3000: return dramControl
        default: return 0
        }
    }

    // $10B0 and $10D0 are the same register (the line address) in the reference.
    private static func dmaRegister(_ offset: UInt32) -> Int { offset == 0x10D0 ? 0xB : Int(offset >> 4) & 0xF }

    private mutating func controllerWrite(_ value: UInt32, _ offset: UInt32) {
        switch offset {
        case 0x0000:
            csr0 = value
            if value & Self.csr0Reset != 0 {
                resetRequested = true
                csr0 &= ~Self.csr0Reset
            }
        case 0x0010:
            csr1 = value
            // CPU interrupt: the board's request to the host.
            if value & 1 != 0 { nbicStatus |= 0x80 } else { nbicStatus &= ~0x80 }
        case 0x0020: csr2 = value
        case 0x0030: slotID = value
        case 0x1000...0x10F0 where offset & 0xF == 0: dma[Self.dmaRegister(offset)] = value
        case 0x2000: vramControl = value
        case 0x3000: dramControl = value
        default: break
        }
    }

    // MARK: Data path

    private mutating func dataPathRead(_ offset: Int) -> UInt32 {
        switch offset {
        case 0x300...0x33C where offset & 3 == 0: return displayOffset
        case 0x340, 0x344, 0x348, 0x350, 0x354, 0x358, 0x35C: return dataPath[(offset - 0x340) / 4]
        case 0x360:
            // The IIC bus stays busy for ten polls after a byte was sent.
            if iicBusy <= 0 { iicStatus &= ~0x8000_0000 } else { iicBusy -= 1 }
            return iicStatus
        default: return 0
        }
    }

    private mutating func dataPathWrite(_ value: UInt32, _ offset: Int) {
        switch offset {
        case 0x300...0x33C where offset & 3 == 0: displayOffset = value
        case 0x340, 0x344, 0x348, 0x350, 0x354, 0x358, 0x35C: dataPath[(offset - 0x340) / 4] = value
        case 0x360, 0x364:
            // A byte for a video chip on the IIC bus; none is modelled.
            iicStatus |= 0x8000_0000
            iicBusy = 10
        default: break
        }
    }

    // MARK: Flash EEPROM

    private mutating func romRead(_ address: Int) -> UInt8 {
        switch romCommand {
        case 0x00: return rom[address]
        case 0x90: return address == 0 ? 0x89 : 0xB4 // manufacturer and device ID
        case 0xA0: // erase verify
            romCommand = 0
            return rom[address]
        case 0xC0: // program verify
            romCommand = 0
            return rom[romLastAddress]
        default: return 0
        }
    }

    private mutating func romWrite(_ value: UInt8, _ address: Int) {
        switch romCommand {
        case 0x40: // program
            rom[address] = value
            romLastAddress = address
            romCommand = 0
        case 0x20 where value == 0x20: // erase, confirmed
            rom = [UInt8](repeating: 0xFF, count: rom.count)
        default: romCommand = value
        }
    }

    // MARK: Host access to the board's NBIC registers, $FsFFFFE8–$FsFFFFFF

    static let nbicID: UInt32 = 0xC000_0001

    /// A byte of the slot's NBIC registers, or nil for a bus error.
    func nbicRead(_ register: UInt32) -> UInt8? {
        switch register & 0x1F {
        case 0x00...0x07: return nil
        case 0x08: return nbicStatus
        case 0x0C: return nbicMask
        case 0x10, 0x14, 0x18, 0x1C: return UInt8(truncatingIfNeeded: Self.nbicID >> (24 - (register & 0xC) * 2))
        default: return 0
        }
    }

    /// False for a bus error.
    mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool {
        activity &+= 1
        switch register & 0x1F {
        case 0x0C: nbicMask = value
        case 0x0D, 0x0E, 0x0F: break
        default: return false
        }
        return true
    }

    // MARK: Picture

    /// The RGBA picture of a copy of video memory: 32 bits a pixel, red first, in rows
    /// of which the screen's width is shown (of 1152 pixels the first 1120, on NeXT's
    /// own screen). Black while the board
    /// blanks its display.
    static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8] {
        let width = screen.width, height = screen.height, videoRowPixels = rowPixels(screen)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { output in
            guard let outputBase = output.baseAddress else { return }
            vram.withUnsafeBytes { source in
                for y in 0..<height {
                    let row = outputBase + y * width * 4
                    if enabled, let sourceBase = source.baseAddress {
                        row.copyMemory(from: sourceBase + y * videoRowPixels * 4, byteCount: width * 4)
                    }
                    let alpha = row.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width { alpha[x * 4 + 3] = 255 }
                }
            }
        }
        return pixels
    }
}

/// A NeXTdimension board in a NextBus slot: its memory and devices, its i860, and the
/// time they keep. The host's processor reaches `board` through the bus; the machine
/// calls `advance` with the time that passed for it.
///
/// A class, so that the bus refers to the board instead of holding it: read from an
/// optional structure, a single flag of it costs a copy of the processor and all.
/// Like the rest of a machine it is used from one thread at a time.
final class Dimension: @unchecked Sendable {
    var cpu = I860XR()
    var board: DimensionBoard

    /// i860 instructions per microsecond of machine time: a 33 MHz processor taken to
    /// execute an instruction a clock.
    var instructionsPerMicrosecond = 33
    // Machine time in nanoseconds, and what is owed to the i860 in thousandths of an
    // instruction.
    private var clock: UInt64 = 0
    private var owed = 0
    // The display blanks 68 times a second and the video output 60 times, each for
    // half its period, first 1 ms after reset.
    private static let displayHalfPeriod: UInt64 = 1_000_000_000 / 136
    private static let videoHalfPeriod: UInt64 = 1_000_000_000 / 120
    private var displayDue: UInt64 = 1_000_000
    private var videoDue: UInt64 = 1_000_000
    private var displayBlank = false
    private var videoBlank = false

    init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard) {
        board = DimensionBoard(rom: rom, slot: slot, banks: banks ?? DimensionBoard.banks(screen), screen: screen)
        kernelNeedsScreen = screen != .standard
        cpu.reset()
    }

    // With another screen than NeXT's own, the i860's kernel is told of it when it
    // starts: the processor has then left the boot ROM's CS8 mode, and the host has
    // loaded the kernel before it let the processor go.
    private var kernelNeedsScreen: Bool
    /// Set when the kernel that was loaded is not one whose screen can be changed.
    private(set) var kernelRefusesScreen = false

    /// Advances the board by `nanoseconds` of machine time: the i860 runs its share of
    /// instructions, and the retrace signals change when they are due. Returns the
    /// instructions the i860 executed: none while it idles.
    @discardableResult
    func advance(nanoseconds: Int) -> Int {
        var remaining = UInt64(max(0, nanoseconds))
        var worked = 0
        while remaining > 0 {
            let slice = min(remaining, min(displayDue, videoDue) - clock)
            clock += slice
            remaining -= slice
            owed += Int(slice) * instructionsPerMicrosecond
            let instructions = owed / 1000
            owed %= 1000
            worked += run(instructions: instructions)
            if clock >= displayDue {
                board.displayBlank(displayBlank)
                displayBlank.toggle()
                displayDue += Self.displayHalfPeriod
            }
            if clock >= videoDue {
                board.videoBlank(videoBlank)
                videoBlank.toggle()
                videoDue += Self.videoHalfPeriod
            }
        }
        return worked
    }

    /// Machine time, in nanoseconds, until a retrace signal next changes.
    var nanosecondsToRetrace: Int { Int(min(displayDue, videoDue) - clock) }

    /// The machine's reset button: the i860 and the board's registers, not its memory.
    func reset() {
        board.resetRegisters()
        cpu.reset()
        kernelNeedsScreen = board.screen != .standard
        idle = false
        quietCalls = 0
    }

    /// Instructions passed over instead of executed while the i860 sat in an idle loop.
    private(set) var idleInstructions = 0
    // The i860 is in a loop that only reads main memory and returns to the very same
    // state, as its kernel is while it has nothing to do: until the board's memory or
    // devices change (`activity`) or the INT pin does, running it changes nothing.
    private(set) var idle = false
    private var idleActivity = 0
    private var idleInterrupt = false
    // Calls in a row that changed nothing on the board, and how many it takes before
    // the processor is watched for such a loop.
    private var quietCalls = 0
    private var quietNeeded = 2
    private static let longestIdleLoop = 64
    // The most an idling processor that something has woken runs in the call that finds
    // it woken. What woke it happened somewhere in the time the call covers; it is
    // taken to have happened near the end, as the processor was idle until then.
    private static let mostAfterWaking = 2700

    /// Runs the i860 for `count` instructions; a reset the board asked for is applied
    /// where it was asked. While the processor idles, the instructions are counted
    /// but not executed. Returns the instructions executed.
    @discardableResult
    func run(instructions count: Int) -> Int {
        var count = count
        if idle {
            if board.activity == idleActivity && board.interruptRequest == idleInterrupt && !board.resetRequested {
                idleInstructions += count
                return 0
            }
            idle = false
            if count > Self.mostAfterWaking {
                idleInstructions += count - Self.mostAfterWaking
                count = Self.mostAfterWaking
            }
        }
        if kernelNeedsScreen, cpu[.dirbase] & 0x80 == 0 {
            kernelNeedsScreen = false
            kernelRefusesScreen = !board.describeScreenToKernel()
        }
        let before = board.activity
        var left = count
        while true {
            if board.resetRequested {
                board.resetRequested = false
                cpu.reset()
                kernelNeedsScreen = board.screen != .standard
            }
            guard left > 0, !cpu.isHalted else { break }
            left -= cpu.run(memory: &board, instructions: left)
        }
        guard board.activity == before, !cpu.isHalted else {
            quietCalls = 0
            return count - left
        }
        quietCalls += 1
        guard quietCalls >= quietNeeded else { return count - left }
        // Watch for the state to come round again within a short loop.
        let start = cpu
        for _ in 0..<Self.longestIdleLoop {
            cpu.cycle(memory: &board)
            guard board.activity == before else { break }
            if cpu.hasSameState(as: start) {
                idle = true
                idleActivity = before
                idleInterrupt = board.interruptRequest
                quietNeeded = 2
                return count - left
            }
        }
        quietCalls = 0
        quietNeeded = min(quietNeeded * 2, 64)
        return count - left
    }
}
