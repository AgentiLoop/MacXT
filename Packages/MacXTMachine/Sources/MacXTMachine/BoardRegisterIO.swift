// Byte read/write decode of the NeXT board register space, written from
// CLEANROOM_SPEC.md (3.5).
// Manual: NetBSD sys/arch/next68k/include/cpu.h lines 126-223 (register addresses). The
//   event counter is as the ROM's own test reads it (system test codes d1 to d3); the fields
//   of system control register 2 are named by the ROMs' monitor; the NeXTstation Color's
//   video command bits are NeXT's (C16_CMD_...). The rest is what the guests were measured to
//   do with each register: CLEANROOM_SPEC.md Part 6.

import Intel82077
import MB8795Ethernet
import MC68HC68T1Clock
import NCR53C90SCSI
import NeXTADB
import NeXTBoardFacts
import NeXTDSP
import NeXTHardclock
import NeXTKMS
import NeXTOpticalController
import NeXTPrinterInterface
import NeXTSerial
import NeXTTurboMemoryController
import NeXTstation

/// Byte-wide access to the board's device registers.
enum BoardRegisterIO {
    static func readByte(at address: UInt32, board: inout BoardRegisters) throws -> UInt8 {
        guard let selectedRegister = DeviceRegisterSelection(address, color: board.color, turbo: board.turbo) else {
            throw MachineError.unmapped(address, write: false)
        }
        return try selectedRegister.readByte(at: address, from: &board)
    }

    static func readByteIfMapped(at address: UInt32, board: inout BoardRegisters) throws -> UInt8? {
        guard let selectedRegister = DeviceRegisterSelection(address, color: board.color, turbo: board.turbo) else { return nil }
        return try selectedRegister.readByte(at: address, from: &board)
    }

    static func writeByteIfMapped(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws -> Bool {
        guard let selectedRegister = DeviceRegisterSelection(address, color: board.color, turbo: board.turbo) else { return false }
        try selectedRegister.writeByte(value, at: address, into: &board)
        return true
    }

    static func writeByte(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws {
        guard let selectedRegister = DeviceRegisterSelection(address, color: board.color, turbo: board.turbo) else {
            throw MachineError.unmapped(address, write: true)
        }
        try selectedRegister.writeByte(value, at: address, into: &board)
    }
}

// MARK: - Address decoding

/// The device register an address selects, with what the device needs to know of it: a
/// register number, a byte lane, or the bit shift of that byte within a 32-bit register.
private enum DeviceRegisterSelection {
    case floppyController(registerOffset: UInt32)
    case dspHostPort(registerIndex: Int)
    case printerInterface(registerOffset: UInt32)
    case scsiController
    case ethernetController
    case eventCounter(byteLane: Int)
    case displayBrightness
    case hardclockTimer(registerIndex: Int)
    case opticalController(registerIndex: Int)
    case appleDesktopBus(registerOffset: UInt32)
    case turboMemoryController(registerOffset: UInt32)
    case colorPaletteDAC(registerIndex: UInt32)
    case colorVideoControl(byteIndex: Int)
    case keyboardMouseSound
    case serialPorts
    case memoryTiming(byteIndex: Int)
    case pendingInterruptStatus(byteShift: UInt32)
    case interruptMask(byteShift: UInt32)
    case systemControlRegister2(byteLane: Int)
    case systemControlRegister1(byteShift: UInt32)
    case slotIdentity(byteShift: UInt32)
    case bmapChip(byteOffset: Int)

    /// The right shift that brings byte `byteLane` (0 = most significant) of a 32-bit register
    /// down to the low byte.
    private static func rightShiftForByteLane(_ byteLane: UInt32) -> UInt32 { (3 &- (byteLane & 3)) &* 8 }

    private static func addressFallsInside(_ address: UInt32, startingAt base: UInt32, length: UInt32) -> Bool {
        address &- base < length
    }

    /// The device window every register below $020C0000 lies in: 192 KiB, one entry an address.
    private static let decodeTableBase: UInt32 = 0x0200_0000
    private static let decodeTableBytes = 0x3_0000

    /// Each board kind's whole decode of the window, worked out once from the priority chain
    /// (`decodedByPriority`): an access in the window is one table load instead of up to 22
    /// range tests. A table is built on its board kind's first device access; addresses outside
    /// the window (the BMAP chip) still go through the chain.
    private static let plainBoardDecodeTable = decodeTable(color: false, turbo: false)
    private static let turboBoardDecodeTable = decodeTable(color: false, turbo: true)
    private static let colorBoardDecodeTable = decodeTable(color: true, turbo: false)
    private static let turboColorBoardDecodeTable = decodeTable(color: true, turbo: true)

    private static func decodeTable(color: Bool, turbo: Bool) -> [DeviceRegisterSelection?] {
        (0..<decodeTableBytes).map { decodedByPriority(decodeTableBase &+ UInt32($0), color: color, turbo: turbo) }
    }

    init?(_ address: UInt32, color: Bool, turbo: Bool) {
        let offsetIntoDecodeWindow = address &- Self.decodeTableBase
        let decodedSelection: DeviceRegisterSelection?
        if offsetIntoDecodeWindow < UInt32(Self.decodeTableBytes) {
            let tableIndex = Int(offsetIntoDecodeWindow)
            switch (color, turbo) {
            case (false, false): decodedSelection = Self.plainBoardDecodeTable[tableIndex]
            case (false, true): decodedSelection = Self.turboBoardDecodeTable[tableIndex]
            case (true, false): decodedSelection = Self.colorBoardDecodeTable[tableIndex]
            case (true, true): decodedSelection = Self.turboColorBoardDecodeTable[tableIndex]
            }
        } else {
            decodedSelection = Self.decodedByPriority(address, color: color, turbo: turbo)
        }
        guard let decodedSelection else { return nil }
        self = decodedSelection
    }

    /// The register an address selects, tested in priority order: the reference the tables
    /// are built from, and the decode of addresses outside their window.
    static func decodedByPriority(_ address: UInt32, color: Bool, turbo: Bool) -> DeviceRegisterSelection? {
        let byteLane = Int(address & 3)
        if let registerOffset = Self.floppyRegisterOffset(address) { return .floppyController(registerOffset: registerOffset) }
        if let registerIndex = DSPBoard.hostRegister(address) { return .dspHostPort(registerIndex: registerIndex) }
        if let registerOffset = Printer.register(address) { return .printerInterface(registerOffset: registerOffset) }
        if ESP.register(address) != nil { return .scsiController }
        if Ethernet.register(address) != nil { return .ethernetController }
        if Self.addressFallsInside(address, startingAt: 0x0201_A000, length: 4) { return .eventCounter(byteLane: byteLane) }
        if let registerIndex = Hardclock.register(address) { return .hardclockTimer(registerIndex: registerIndex) }
        if let registerIndex = OpticalController.register(address) { return .opticalController(registerIndex: registerIndex) }
        if turbo, let registerOffset = ADB.register(address) { return .appleDesktopBus(registerOffset: registerOffset) }
        if turbo, let registerOffset = TMC.register(address) { return .turboMemoryController(registerOffset: registerOffset) }
        if color, let colorRegister = StationBoard.colorRegister(at: address, turbo: turbo) {
            switch colorRegister {
            case .dac(let registerIndex): return .colorPaletteDAC(registerIndex: registerIndex)
            case .videoByte(let byteIndex): return .colorVideoControl(byteIndex: byteIndex)
            }
        }
        if KMS.register(address) != nil { return .keyboardMouseSound }
        if SerialPorts.contains(address) { return .serialPorts }
        if address == 0x0201_0000 { return .displayBrightness }
        if Self.addressFallsInside(address, startingAt: 0x0200_6010, length: 5) {
            return .memoryTiming(byteIndex: Int(address - 0x0200_6010))
        }
        if Self.addressFallsInside(address, startingAt: 0x0200_7000, length: 4) {
            return .pendingInterruptStatus(byteShift: Self.rightShiftForByteLane(address))
        }
        if Self.addressFallsInside(address, startingAt: 0x0200_7800, length: 4) {
            return .interruptMask(byteShift: Self.rightShiftForByteLane(address))
        }
        if Self.addressFallsInside(address, startingAt: 0x0200_D000, length: 4) { return .systemControlRegister2(byteLane: byteLane) }
        if Self.addressFallsInside(address, startingAt: 0x0200_C000, length: 4) {
            return .systemControlRegister1(byteShift: Self.rightShiftForByteLane(address))
        }
        if Self.addressFallsInside(address, startingAt: 0x0200_C800, length: 4) {
            return .slotIdentity(byteShift: Self.rightShiftForByteLane(address))
        }
        let addressWithoutTopBit = address & 0x7FFF_FFFF
        if !turbo, Self.addressFallsInside(addressWithoutTopBit, startingAt: 0x020C_0000, length: 0x40) {
            return .bmapChip(byteOffset: Int(addressWithoutTopBit - 0x020C_0000))
        }
        return nil
    }

    private static func floppyRegisterOffset(_ address: UInt32) -> UInt32? {
        let registerOffset = address &- 0x0201_4100
        return registerOffset <= 8 ? registerOffset : nil
    }
}

// MARK: - Reads

private extension DeviceRegisterSelection {
    func readByte(at address: UInt32, from board: inout BoardRegisters) throws -> UInt8 {
        switch self {
        case .floppyController(let registerOffset):
            return board.floppy.read(registerOffset, interrupts: &board.pendingInterruptBits)
        case .dspHostPort(let registerIndex):
            board.syncDSP()
            defer { board.updateDSPInterrupt() }
            return board.dspBoard.readHostPort(registerIndex)
        case .printerInterface(let registerOffset):
            return board.printer.readByte(registerOffset)
        case .scsiController:
            return try board.esp.readByte(at: address, interrupts: &board.pendingInterruptBits)
        case .ethernetController:
            guard let byte = board.ethernet.readByte(at: address) else { throw NeXTBusError(address: address, write: false) }
            return byte
        case .eventCounter(let byteLane):
            // Reading the first byte latches the count; the three after it are its 20 bits.
            if byteLane == 0 { board.eventLatch = UInt32(truncatingIfNeeded: board.microseconds) & 0xF_FFFF }
            return byteLane == 0 ? 0 : UInt8(truncatingIfNeeded: board.eventLatch >> UInt32(24 - 8 * byteLane))
        case .hardclockTimer(let registerIndex):
            return board.hardclock.readByte(registerIndex, now: board.microseconds, interrupts: &board.pendingInterruptBits)
        case .opticalController(let registerIndex):
            return board.optical.readByte(registerIndex)
        case .appleDesktopBus(let registerOffset):
            return Self.byteOfLongRegister(board.adb.longRead(registerOffset), selectedBy: address)
        case .turboMemoryController(let registerOffset):
            return board.tmc.readByte(registerOffset)
        case .colorPaletteDAC(let registerIndex):
            return board.ramdac.readByte(registerIndex)
        case .colorVideoControl(let byteIndex):
            return board.colorVideo[byteIndex]
        case .keyboardMouseSound:
            return board.kms.readByte(at: address, interrupts: &board.pendingInterruptBits)
        case .serialPorts:
            return board.scc.readByte(at: address, interrupts: &board.pendingInterruptBits)
        case .displayBrightness:
            return board.brightness
        case .memoryTiming(let byteIndex):
            return board.memoryTiming[byteIndex]
        case .pendingInterruptStatus(let byteShift):
            return UInt8(truncatingIfNeeded: board.pendingInterruptBits >> byteShift)
        case .interruptMask(let byteShift):
            return UInt8(truncatingIfNeeded: board.irqMask >> byteShift)
        case .systemControlRegister2(let byteLane):
            return board.systemControl2[byteLane]
        case .systemControlRegister1(let byteShift):
            return UInt8(truncatingIfNeeded: board.systemControl1 >> byteShift)
        case .slotIdentity:
            // The board's slot in the most significant four bits: slot 0.
            return 0
        case .bmapChip(let byteOffset):
            // Bit $20 of byte $34 reads 1 while nothing is attached to the network connector.
            guard byteOffset == 0x34 else { return board.bmap[byteOffset] }
            return board.ethernet.network == nil ? board.bmap[byteOffset] | 0x20 : board.bmap[byteOffset] & ~0x20
        }
    }

    static func byteOfLongRegister(_ longRegister: UInt32, selectedBy address: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: longRegister >> ((3 - (address & 3)) * 8))
    }
}

// MARK: - Writes

private extension DeviceRegisterSelection {
    func writeByte(_ value: UInt8, at address: UInt32, into board: inout BoardRegisters) throws {
        switch self {
        case .floppyController(let registerOffset):
            try board.floppy.write(value, to: registerOffset, now: board.microseconds, interrupts: &board.pendingInterruptBits)
        case .dspHostPort(let registerIndex):
            board.syncDSP()
            board.dspBoard.writeHostPort(value, register: registerIndex)
            board.updateDSPInterrupt()
        case .printerInterface(let registerOffset):
            try board.printer.writeByte(value, register: registerOffset)
        case .scsiController:
            try board.esp.writeByte(value, at: address, interrupts: &board.pendingInterruptBits)
        case .ethernetController:
            board.ethernet.writeByte(value, at: address, interrupts: &board.pendingInterruptBits)
        case .eventCounter:
            break       // no guest writes it
        case .hardclockTimer(let registerIndex):
            board.hardclock.writeByte(value, register: registerIndex, now: board.microseconds)
        case .opticalController(let registerIndex):
            board.optical.writeByte(value, register: registerIndex)
        case .appleDesktopBus(let registerOffset):
            throw ADB.Unsupported.byteWrite(registerOffset)
        case .turboMemoryController(let registerOffset):
            board.tmc.writeByte(value, offset: registerOffset, interrupts: &board.pendingInterruptBits)
        case .colorPaletteDAC(let registerIndex):
            board.ramdac.writeByte(value, register: registerIndex)
        case .colorVideoControl(let byteIndex):
            board.colorVideo[byteIndex] = value
            // NeXT's C16_CMD_CLRINTR.
            if byteIndex == 0, value & 1 == 1 { board.pendingInterruptBits &= ~BoardRegisters.retraceIRQ }
        case .keyboardMouseSound:
            try board.kms.writeByte(value, at: address, interrupts: &board.pendingInterruptBits)
        case .serialPorts:
            try board.scc.writeByte(value, at: address, interrupts: &board.pendingInterruptBits)
        case .displayBrightness:
            board.brightness = value
        case .memoryTiming(let byteIndex):
            board.memoryTiming[byteIndex] = value
        case .pendingInterruptStatus:
            break       // the devices set and clear its bits; no guest writes it
        case .interruptMask(let byteShift):
            board.irqMask = Self.longRegister(board.irqMask, replacingByteAt: byteShift, with: value)
        case .systemControlRegister2(let byteLane):
            try SystemControlRegister2Writes.write(value, toByteLane: byteLane, of: &board)
        case .systemControlRegister1, .slotIdentity:
            break
        case .bmapChip(let byteOffset):
            // The kernels write $90 to byte $34 for the twisted-pair connector and $00 or $20
            // for the other.
            if byteOffset == 0x34 { board.twistedPair = value & 0x90 == 0x90 }
            board.bmap[byteOffset] = value
            if byteOffset == 0x0C { board.updateDSPInterrupt() }
        }
    }

    static func longRegister(_ longRegister: UInt32, replacingByteAt byteShift: UInt32, with byte: UInt8) -> UInt32 {
        longRegister & ~(UInt32(0xFF) << byteShift) | UInt32(byte) << byteShift
    }
}

/// System control register 2, one byte lane at a time.
private enum SystemControlRegister2Writes {
    static func write(_ value: UInt8, toByteLane byteLane: Int, of board: inout BoardRegisters) throws {
        switch byteLane {
        case 0:
            guard value & SCR2.remoteInterrupt == 0 else { throw BoardRegisters.UnsupportedControl.remoteInterrupt }
            let changedSoftwareInterruptBits = UInt32((board.systemControl2[0] ^ value) & SCR2.softwareInterrupts)
            board.pendingInterruptBits = board.pendingInterruptBits & ~changedSoftwareInterruptBits
                | UInt32(value) & changedSoftwareInterruptBits
            board.syncDSP()
            board.dspBoard.writeControl(value)
            board.systemControl2[0] = value
            board.updateDSPInterrupt()
        case 1 where board.turbo:
            board.systemControl2[1] = value
            board.updateDSPInterrupt()
        case 2:
            board.systemControl2[2] = try clockRealTimeClockSerialLines(value, previousLaneValue: board.systemControl2[2],
                                                                        &board.rtc)
        case 3:
            board.syncDSP()
            board.dspBoard.memoryEnable(scr2Byte3: value)
            board.systemControl2[3] = value
            board.updateDSPInterrupt()
        default:
            board.systemControl2[byteLane] = value
        }
    }

    /// The clock chip's three lines, as NetBSD's next68k rtc.c drives them: "rtce" enables the
    /// serial interface, a falling "rtclk" clocks one bit out of "rtdata" and the chip's reply
    /// back into it. Returns what the lane then holds.
    private static func clockRealTimeClockSerialLines(_ value: UInt8, previousLaneValue: UInt8,
                                                      _ realTimeClock: inout RTCSerial) throws -> UInt8 {
        guard value & SCR2.clockEnable != 0 else {
            realTimeClock.resetInterface()
            return value
        }
        if previousLaneValue & SCR2.clockEnable == 0 { realTimeClock.startInterface() }
        let serialClockFell = previousLaneValue & SCR2.clockClock != 0 && value & SCR2.clockClock == 0
        guard serialClockFell else { return value }
        let chipReplyBit = try realTimeClock.exchange(value & SCR2.clockData != 0)
        return chipReplyBit ? value | SCR2.clockData : value & ~SCR2.clockData
    }
}
