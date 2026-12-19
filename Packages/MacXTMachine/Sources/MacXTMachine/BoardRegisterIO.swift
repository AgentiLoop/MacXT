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
import NeXTHardclock
import NeXTOpticalController
import NeXTPrinterInterface
import NeXTSerial
import NeXTTurboMemoryController
import NeXTstation

/// Byte-wide access to the board's device registers.
enum BoardRegisterIO {
    static func readByte(at address: UInt32, board: inout BoardRegisters) throws -> UInt8 {
        guard let port = Port(address, color: board.color, turbo: board.turbo) else {
            throw MachineError.unmapped(address, write: false)
        }
        return try port.read(address, &board)
    }

    static func readByteIfMapped(at address: UInt32, board: inout BoardRegisters) throws -> UInt8? {
        guard let port = Port(address, color: board.color, turbo: board.turbo) else { return nil }
        return try port.read(address, &board)
    }

    static func writeByteIfMapped(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws -> Bool {
        guard let port = Port(address, color: board.color, turbo: board.turbo) else { return false }
        try port.write(value, address, &board)
        return true
    }

    static func writeByte(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws {
        guard let port = Port(address, color: board.color, turbo: board.turbo) else {
            throw MachineError.unmapped(address, write: true)
        }
        try port.write(value, address, &board)
    }
}

// MARK: - Address decoding

/// The register an address selects, tried in a fixed priority order.
private enum Port {
    case floppy(UInt32)
    case dspHost
    case printer(UInt32)
    case esp
    case ethernet
    case eventCounter(Int)
    case brightness
    case hardclock(Int)
    case optical(Int)
    case adb
    case tmc(UInt32)
    case ramdac(UInt32)
    case colorVideo(Int)
    case kms
    case scc
    case memoryTiming(Int)
    case interruptStatus(UInt32)
    case irqMask(UInt32)
    case scr2(Int)
    case scr1(UInt32)
    case slotID(UInt32)
    case bmap(Int)

    /// Bit shift that puts byte `lane` (0 = most significant) of a long into the low byte.
    private static func shift(_ lane: UInt32) -> UInt32 { (3 &- (lane & 3)) &* 8 }

    private static func within(_ address: UInt32, _ base: UInt32, _ length: UInt32) -> Bool {
        address &- base < length
    }

    init?(_ a: UInt32, color: Bool, turbo: Bool) {
        let lane = Int(a & 3)
        if let r = Self.floppyOffset(a) { self = .floppy(r) }
        else if Self.within(a, 0x0200_8000, 0x2000) { self = .dspHost }
        else if let r = Printer.register(a) { self = .printer(r) }
        else if ESP.register(a) != nil { self = .esp }
        else if Ethernet.register(a, turbo: turbo) != nil { self = .ethernet }
        else if Self.within(a, 0x0201_A000, 4) { self = .eventCounter(lane) }
        else if let r = Hardclock.register(a) { self = .hardclock(r) }
        else if let r = OpticalController.register(a) { self = .optical(r) }
        else if turbo, ADB.contains(a) { self = .adb }
        else if turbo, let r = TMC.register(a) { self = .tmc(r) }
        else if color, let register = StationBoard.colorRegister(at: a, turbo: turbo) {
            switch register {
            case .dac(let r): self = .ramdac(r)
            case .videoByte(let i): self = .colorVideo(i)
            }
        }
        else if Self.within(a, 0x0200_E000, 0x1000) { self = .kms }
        else if SerialPorts.contains(a) { self = .scc }
        else if a == 0x0201_0000 { self = .brightness }
        else if Self.within(a, 0x0200_6010, 5) { self = .memoryTiming(Int(a - 0x0200_6010)) }
        else if Self.within(a, 0x0200_7000, 4) { self = .interruptStatus(Self.shift(a)) }
        else if Self.within(a, 0x0200_7800, 4) { self = .irqMask(Self.shift(a)) }
        else if Self.within(a, 0x0200_D000, 4) { self = .scr2(lane) }
        else if Self.within(a, 0x0200_C000, 4) { self = .scr1(Self.shift(a)) }
        else if Self.within(a, 0x0200_C800, 4) { self = .slotID(Self.shift(a)) }
        else if !turbo, Self.within(a & 0x7FFF_FFFF, 0x020C_0000, 0x40) {
            self = .bmap(Int((a & 0x7FFF_FFFF) - 0x020C_0000))
        }
        else { return nil }
    }

    private static func floppyOffset(_ a: UInt32) -> UInt32? {
        let offset = a &- 0x0201_4100
        return offset <= 8 ? offset : nil
    }

}

// MARK: - Reads

private extension Port {
    func read(_ a: UInt32, _ b: inout BoardRegisters) throws -> UInt8 {
        switch self {
        case .floppy(let r):
            return b.floppy.read(r, interrupts: &b.interruptStatus)
        case .dspHost:
            b.syncDSP()
            defer { b.updateDSPInterrupt() }
            return b.dspBoard.readHostPort(a)
        case .printer(let r):
            return b.printer.readByte(r, interrupts: &b.interruptStatus)
        case .esp:
            return try b.esp.readByte(at: a, interrupts: &b.interruptStatus)
        case .ethernet:
            do {
                return try b.ethernet.readByte(at: a)
            } catch let fault as Ethernet.BusError {
                throw NeXTBusError(address: fault.address, write: fault.write)
            }
        case .eventCounter(let lane):
            // Reading the first byte latches the count; the three after it are its 20 bits.
            if lane == 0 { b.eventLatch = UInt32(truncatingIfNeeded: b.microseconds) & 0xF_FFFF }
            return lane == 0 ? 0 : UInt8(truncatingIfNeeded: b.eventLatch >> UInt32(24 - 8 * lane))
        case .hardclock(let r):
            return b.hardclock.readByte(r, now: b.microseconds, interrupts: &b.interruptStatus)
        case .optical(let r):
            return b.optical.readByte(r)
        case .adb:
            guard let long = b.adb.longRead(a & 0xFC) else { throw NeXTBusError(address: a, write: false) }
            return Self.lane(of: long, a)
        case .tmc(let r):
            return b.tmc.readByte(r)
        case .ramdac(let r):
            return b.ramdac.readByte(r)
        case .colorVideo(let i):
            return b.colorVideo[i]
        case .kms:
            return b.kms.readByte(at: a, interrupts: &b.interruptStatus)
        case .scc:
            return b.scc.readByte(at: a, interrupts: &b.interruptStatus)
        case .brightness:
            return b.brightness
        case .memoryTiming(let i):
            return b.memoryTiming[i]
        case .interruptStatus(let s):
            return UInt8(truncatingIfNeeded: b.interruptStatus >> s)
        case .irqMask(let s):
            return UInt8(truncatingIfNeeded: b.irqMask >> s)
        case .scr2(let i):
            return b.systemControl2[i]
        case .scr1(let s):
            return UInt8(truncatingIfNeeded: b.systemControl1 >> s)
        case .slotID:
            // The board's slot in the most significant four bits: slot 0.
            return 0
        case .bmap(let i):
            // Bit $20 of byte $34 reads 1 while nothing is attached to the network connector.
            guard i == 0x34 else { return b.bmap[i] }
            return b.ethernet.network == nil ? b.bmap[i] | 0x20 : b.bmap[i] & ~0x20
        }
    }

    static func lane(of long: UInt32, _ a: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: long >> ((3 - (a & 3)) * 8))
    }
}

// MARK: - Writes

private extension Port {
    func write(_ v: UInt8, _ a: UInt32, _ b: inout BoardRegisters) throws {
        switch self {
        case .floppy(let r):
            try b.floppy.write(v, to: r, now: b.microseconds, interrupts: &b.interruptStatus)
        case .dspHost:
            b.syncDSP()
            b.dspBoard.writeHostPort(v, address: a)
            b.updateDSPInterrupt()
        case .printer(let r):
            try b.printer.writeByte(v, register: r, interrupts: &b.interruptStatus)
        case .esp:
            try b.esp.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .ethernet:
            b.ethernet.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .eventCounter:
            break       // no guest writes it
        case .hardclock(let r):
            b.hardclock.writeByte(v, register: r, now: b.microseconds, interrupts: &b.interruptStatus)
        case .optical(let r):
            b.optical.writeByte(v, register: r)
        case .adb:
            throw NeXTBusError(address: a, write: true)
        case .tmc(let r):
            b.tmc.writeByte(v, offset: r, interrupts: &b.interruptStatus)
        case .ramdac(let r):
            b.ramdac.writeByte(v, register: r)
        case .colorVideo(let i):
            b.colorVideo[i] = v
            // NeXT's C16_CMD_CLRINTR.
            if i == 0, v & 1 == 1 { b.interruptStatus &= ~BoardRegisters.retraceIRQ }
        case .kms:
            try b.kms.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .scc:
            try b.scc.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .brightness:
            b.brightness = v
        case .memoryTiming(let i):
            b.memoryTiming[i] = v
        case .interruptStatus:
            break       // the devices set and clear its bits; no guest writes it
        case .irqMask(let s):
            b.irqMask = Self.merge(v, into: b.irqMask, at: s)
        case .scr2(let lane):
            try SystemControl2.write(v, lane: lane, &b)
        case .scr1, .slotID:
            break
        case .bmap(let i):
            // The kernels write $90 to byte $34 for the twisted-pair connector and $00 or $20
            // for the other.
            if i == 0x34 { b.twistedPair = v & 0x90 == 0x90 }
            b.bmap[i] = v
            if i == 0x0C { b.updateDSPInterrupt() }
        }
    }

    static func merge(_ byte: UInt8, into long: UInt32, at shift: UInt32) -> UInt32 {
        long & ~(UInt32(0xFF) << shift) | UInt32(byte) << shift
    }
}

/// System control register 2, one byte lane at a time.
private enum SystemControl2 {
    static func write(_ v: UInt8, lane: Int, _ b: inout BoardRegisters) throws {
        switch lane {
        case 0:
            guard v & SCR2.remoteInterrupt == 0 else { throw BoardRegisters.UnsupportedControl.remoteInterrupt }
            let softBits = UInt32((b.systemControl2[0] ^ v) & SCR2.softwareInterrupts)
            b.interruptStatus = b.interruptStatus & ~softBits | UInt32(v) & softBits
            b.syncDSP()
            b.dspBoard.writeControl(v)
            b.systemControl2[0] = v
            b.updateDSPInterrupt()
        case 1 where b.turbo:
            b.systemControl2[1] = v
            b.updateDSPInterrupt()
        case 2:
            b.systemControl2[2] = try clockRTC(v, before: b.systemControl2[2], &b.rtc)
        case 3:
            b.syncDSP()
            b.dspBoard.memoryEnable(scr2Byte3: v)
            b.systemControl2[3] = v
            b.updateDSPInterrupt()
        default:
            b.systemControl2[lane] = v
        }
    }

    /// The clock chip's three lines, as NetBSD's next68k rtc.c drives them: "rtce" enables the
    /// serial interface, a falling "rtclk" clocks one bit out of "rtdata" and the chip's reply
    /// back into it. Returns what the lane then holds.
    private static func clockRTC(_ v: UInt8, before: UInt8, _ rtc: inout RTCSerial) throws -> UInt8 {
        guard v & SCR2.clockEnable != 0 else {
            rtc.resetInterface()
            return v
        }
        if before & SCR2.clockEnable == 0 { rtc.startInterface() }
        let clockFell = before & SCR2.clockClock != 0 && v & SCR2.clockClock == 0
        guard clockFell else { return v }
        let reply = try rtc.exchange(v & SCR2.clockData != 0)
        return reply ? v | SCR2.clockData : v & ~SCR2.clockData
    }
}
