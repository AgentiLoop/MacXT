// Clean-room byte read/write decode of the NeXT board register space, including the
// drive-less floppy controller subset, written from CLEANROOM_SPEC.md (3.5) only.

import MB8795Ethernet
import MC68HC68T1Clock
import NCR53C90SCSI
import NeXTADB
import NeXTHardclock
import NeXTOpticalController
import NeXTPrinterInterface
import NeXTTurboMemoryController

/// Byte-wide access to the board's device registers.
enum BoardRegisterIO {
    /// Takes the board's three fixed traits, not the board: passing the whole board
    /// copied it on every device register access.
    static func contains(_ address: UInt32, model: CPUModel, color: Bool, turbo: Bool) -> Bool {
        Port(address, model: model, color: color, turbo: turbo) != nil
    }

    static func readByte(at address: UInt32, board: inout BoardRegisters) throws -> UInt8 {
        guard let port = Port(address, model: board.model, color: board.color, turbo: board.turbo) else {
            throw MachineError.unmapped(address, write: false)
        }
        return try port.read(address, &board)
    }

    static func readByteIfMapped(at address: UInt32, board: inout BoardRegisters) throws -> UInt8? {
        guard let port = Port(address, model: board.model, color: board.color, turbo: board.turbo) else { return nil }
        return try port.read(address, &board)
    }

    static func writeByteIfMapped(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws -> Bool {
        guard let port = Port(address, model: board.model, color: board.color, turbo: board.turbo) else { return false }
        try port.write(value, address, &board)
        return true
    }

    static func writeByte(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws {
        guard let port = Port(address, model: board.model, color: board.color, turbo: board.turbo) else {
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
    case hardclock(Int)
    case optical(Int)
    case adb
    case tmc(UInt32)
    case ramdac(UInt32)
    case colorVideo(Int)
    case kms
    case scc
    case brightness(Int)
    case memoryTiming(Int)
    case interruptStatus(UInt32)
    case interruptMask(UInt32)
    case scr2(Int)
    case scr1(UInt32)
    case slotID(UInt32)
    case bmap(Int)

    /// Bit shift that puts byte `lane` (0 = most significant) of a long into the low byte.
    private static func shift(_ lane: UInt32) -> UInt32 { (3 &- (lane & 3)) &* 8 }

    private static func within(_ address: UInt32, _ base: UInt32, _ length: UInt32) -> Bool {
        address &- base < length
    }

    init?(_ a: UInt32, model: CPUModel, color: Bool, turbo: Bool) {
        let lane = Int(a & 3)
        if let r = Self.floppyOffset(a) { self = .floppy(r) }
        else if Self.within(a, 0x0200_8000, 0x2000) { self = .dspHost }
        else if let r = Printer.register(a) { self = .printer(r) }
        else if ESP.register(a) != nil { self = .esp }
        else if Ethernet.register(a, turbo: turbo) != nil { self = .ethernet }
        else if Self.within(a, 0x0201_A000, 0x2000) { self = .eventCounter(lane) }
        else if let r = Hardclock.register(a) { self = .hardclock(r) }
        else if let r = OpticalController.register(a) { self = .optical(r) }
        else if turbo, ADB.contains(a) { self = .adb }
        else if turbo, let r = TMC.register(a) { self = .tmc(r) }
        else if let c = Self.colorSlot(a, color: color, turbo: turbo) { self = c < 4 ? .ramdac(UInt32(c)) : .colorVideo(c - 4) }
        else if Self.within(a, 0x0200_E000, 0x1000) { self = .kms }
        else if SCC.contains(a) { self = .scc }
        else if Self.within(a, 0x0201_0000, 4) { self = .brightness(lane) }
        else if Self.within(a, 0x0200_6010, 5) { self = .memoryTiming(Int(a - 0x0200_6010)) }
        else if Self.within(a, 0x0200_7000, 4) { self = .interruptStatus(Self.shift(a)) }
        else if Self.within(a, 0x0200_7800, 4) { self = .interruptMask(Self.shift(a)) }
        else if Self.within(a, 0x0200_D000, 4) { self = .scr2(lane) }
        else if Self.within(a, 0x0200_C000, 4) { self = .scr1(Self.shift(a)) }
        else if Self.within(a, 0x0200_C800, 4) { self = .slotID(Self.shift(a)) }
        else if model == .m68040, !turbo, Self.within(a & 0x7FFF_FFFF, 0x020C_0000, 0x40) {
            self = .bmap(Int((a & 0x7FFF_FFFF) - 0x020C_0000))
        }
        else { return nil }
    }

    private static func floppyOffset(_ a: UInt32) -> UInt32? {
        guard within(a, 0x0201_4000, 0x2000) else { return nil }
        let d = (a - 0x0200_0000) & 0x1_E12F
        return d >= 0x1_4100 && d <= 0x1_4108 ? d - 0x1_4100 : nil
    }

    /// 0–3 RAMDAC, 4–6 colour video bytes.
    private static func colorSlot(_ a: UInt32, color: Bool, turbo: Bool) -> Int? {
        guard color else { return nil }
        if turbo { return within(a, 0x0201_C000, 0x2000) ? Int(a & 3) : nil }
        guard within(a, 0x0201_8000, 0x2000) else { return nil }
        let d = (a - 0x0200_0000) & 0x1_E1FF
        if (0x1_8100...0x1_8103).contains(d) { return Int(a & 3) }
        switch d {
        case 0x1_8180: return 4
        case 0x1_8190: return 5
        case 0x1_8198: return 6
        default: return nil
        }
    }
}

// MARK: - Reads

private extension Port {
    func read(_ a: UInt32, _ b: inout BoardRegisters) throws -> UInt8 {
        switch self {
        case .floppy(let r):
            return try FloppyRegisters.read(r, at: a, &b)
        case .dspHost:
            defer { b.updateDSPInterrupt() }
            return b.dspBoard.readHostPort(a)
        case .printer(let r):
            return b.printer.readByte(r, interrupts: &b.interruptStatus)
        case .esp:
            return try b.esp.readByte(at: a, interrupts: &b.interruptStatus)
        case .ethernet:
            do {
                return try b.ethernet.readByte(at: a, savedNibble: b.dma.ethernetSavedNibble)
            } catch let fault as Ethernet.BusError {
                throw NeXTBusError(address: fault.address, write: fault.write)
            }
        case .eventCounter(let lane):
            if lane == 0 {
                let elapsed = UInt32(truncatingIfNeeded: b.microseconds - b.eventCounterStart) & 0xF_FFFF
                for i in 0..<4 { b.eventCounter[i] = UInt8(truncatingIfNeeded: elapsed >> (24 - 8 * i)) }
            }
            return b.eventCounter[lane]
        case .hardclock(let r):
            return b.hardclock.readByte(r, now: b.microseconds, interrupts: &b.interruptStatus)
        case .optical(let r):
            return b.optical.readByte(r)
        case .adb:
            guard let long = b.adb.readLong(a & 0xFC) else { throw NeXTBusError(address: a, write: false) }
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
        case .brightness(let i):
            return b.brightness[i]
        case .memoryTiming(let i):
            return b.memoryTiming[i]
        case .interruptStatus(let s):
            return UInt8(truncatingIfNeeded: b.interruptStatus >> s)
        case .interruptMask(let s):
            let visible = b.turbo ? b.interruptMask & ~BoardRegisters.turboMaskZeroBits : b.interruptMask
            return UInt8(truncatingIfNeeded: visible >> s)
        case .scr2(let i):
            return b.systemControl2[i]
        case .scr1(let s):
            return UInt8(truncatingIfNeeded: b.systemControl1 >> s)
        case .slotID(let s):
            return b.turbo ? UInt8(truncatingIfNeeded: b.systemControl1 >> s) : 0
        case .bmap(let i):
            guard i == 0x34 else { return b.bmap[i] }
            let link: UInt8 = b.ethernet.network == nil ? 0x20 : 0x10
            return b.bmap[i] & 0xCF | link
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
            try FloppyRegisters.write(v, to: r, at: a, &b)
        case .dspHost:
            b.dspBoard.writeHostPort(v, address: a)
            b.updateDSPInterrupt()
        case .printer(let r):
            try b.printer.writeByte(v, register: r, interrupts: &b.interruptStatus)
        case .esp:
            try b.esp.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .ethernet:
            b.ethernet.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .eventCounter(let lane):
            b.eventCounter[lane] = v
            if lane == 0 { b.eventCounterStart = b.microseconds }
        case .hardclock(let r):
            b.hardclock.writeByte(v, register: r, now: b.microseconds, interrupts: &b.interruptStatus)
        case .optical(let r):
            let masked = b.isCube030 && r == 4 ? v & 0xFD : v
            try b.optical.writeByte(masked, register: r, interrupts: &b.interruptStatus)
        case .adb:
            throw NeXTBusError(address: a, write: true)
        case .tmc(let r):
            b.tmc.writeByte(v, offset: r, interrupts: &b.interruptStatus)
        case .ramdac(let r):
            b.ramdac.writeByte(v, register: r)
        case .colorVideo(let i):
            b.colorVideo[i] = v
            if i == 0, v & 1 == 1 { b.interruptStatus &= ~BoardRegisters.colorRetraceInterrupt }
        case .kms:
            try b.kms.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .scc:
            try b.scc.writeByte(v, at: a, interrupts: &b.interruptStatus)
        case .brightness(let i):
            b.brightness[i] = v
        case .memoryTiming(let i):
            b.memoryTiming[i] = v
        case .interruptStatus(let s):
            b.interruptStatus = Self.merge(v, into: b.interruptStatus, at: s)
        case .interruptMask(let s):
            let forced = b.turbo ? BoardRegisters.turboMaskZeroBits : 0
            b.interruptMask = Self.merge(v, into: b.interruptMask, at: s) | forced
        case .scr2(let lane):
            try SystemControl2.write(v, lane: lane, &b)
        case .scr1, .slotID:
            break
        case .bmap(let i):
            if i == 0x34 {
                switch (v ^ b.bmap[i]) & 0x90 == 0 ? nil : v & 0x90 {
                case 0x90?: b.twistedPairSelected = true
                case 0?: b.twistedPairSelected = false
                default: break
                }
            }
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
            guard v & 0x04 == 0 else { throw BoardRegisters.UnsupportedControl.remoteInterrupt }
            let softBits = UInt32((b.systemControl2[0] ^ v) & 0x03)
            b.interruptStatus = b.interruptStatus & ~softBits | UInt32(v) & softBits
            b.dspBoard.writeControl(v)
            b.systemControl2[0] = v
            b.updateDSPInterrupt()
        case 1 where b.turbo:
            b.systemControl2[1] = v
            b.updateDSPInterrupt()
        case 2:
            b.systemControl2[2] = try clockRTC(v, prior: b.systemControl2[2], &b.rtc)
        case 3:
            b.dspBoard.memoryEnable(scr2Byte3: v)
            b.systemControl2[3] = v
            b.updateDSPInterrupt()
        default:
            b.systemControl2[lane] = v
        }
    }

    /// Bit 0 enables the serial interface, a falling bit 1 clocks one bit out of bit 2 and
    /// the reply back into it. Returns what the lane then holds.
    private static func clockRTC(_ v: UInt8, prior: UInt8, _ rtc: inout RTCSerial) throws -> UInt8 {
        let enabled = v & 1 != 0
        guard enabled else {
            rtc.resetInterface()
            return v
        }
        if prior & 1 == 0 { rtc.startInterface() }
        let clockFell = prior & 2 != 0 && v & 2 == 0
        guard clockFell else { return v }
        let reply = try rtc.exchange(v & 4 != 0)
        return reply ? v | 4 : v & 0xFB
    }
}

// MARK: - Floppy controller block

private enum FloppyRegisters {
    private static func identity(_ r: UInt32, turbo: Bool, color: Bool) -> UInt8? {
        switch (r, turbo, color) {
        case (3, true, true): 0x03
        case (3, true, false): 0x00
        case (3, false, _): 0x03
        case (6, true, true): 0xC0
        case (6, true, false): 0xF0
        case (6, false, _): 0x41
        default: nil
        }
    }

    static func read(_ r: UInt32, at a: UInt32, _ b: inout BoardRegisters) throws -> UInt8 {
        // Through optional chaining the drive is changed in place; a copy written back
        // would duplicate its buffers on every access.
        if b.floppy != nil {
            if let id = identity(r, turbo: b.turbo, color: b.color) { return id }
            return b.floppy?.read(r, interrupts: &b.interruptStatus) ?? 0
        }
        if r == 8 { return b.isCube030 ? 0x00 : 0x04 }
        if b.isCube030 { throw NeXTBusError(address: a, write: false) }
        if let id = identity(r, turbo: b.turbo, color: b.color) { return id }
        switch r {
        case 0: return b.floppyInterruptPending ? 0x82 : 0x02
        case 1: return 0xC0
        case 2: return b.floppyDOR & 0x0F
        case 4: return b.floppyMainStatus
        case 5:
            b.floppyMainStatus = 0x80
            lowerInterrupt(&b)
            return 0
        case 7: return 0
        default: throw MachineError.unmapped(a, write: false)
        }
    }

    static func write(_ v: UInt8, to r: UInt32, at a: UInt32, _ b: inout BoardRegisters) throws {
        if b.floppy != nil {
            let now = b.microseconds
            try b.floppy?.write(v, to: r, now: now, interrupts: &b.interruptStatus)
            return
        }
        if r == 8 {
            if v & 0x20 != 0 { b.resetFloppy() }
            return
        }
        if b.isCube030 { throw NeXTBusError(address: a, write: true) }
        switch r {
        case 5:
            try fifo(v, at: a, &b)
            b.floppyMainStatus |= 0x80
        case 7:
            break
        case 4 where v & 0x80 != 0:
            abandonCommand(&b)
            b.floppyMainStatus = b.floppyMainStatus & 0xBF | 0x80
            b.floppyPollDeadline = b.microseconds + 1_000_000
        case 4:
            break
        case 2:
            let resetEdge = (b.floppyDOR ^ v) & 0x04 != 0
            b.floppyDOR = v
            guard resetEdge else { return }
            abandonCommand(&b)
            let running = v & 0x04 != 0
            b.floppyPollDeadline = running ? b.microseconds + 1_000_000 : nil
            if running { b.floppyMainStatus = b.floppyMainStatus & 0xBF | 0x80 }
        default:
            throw MachineError.unmapped(a, write: true)
        }
    }

    private static func fifo(_ v: UInt8, at a: UInt32, _ b: inout BoardRegisters) throws {
        if b.floppyPerpendicularPending {
            b.floppyPerpendicularPending = false
            return
        }
        if b.floppySpecifyRemaining > 0 {
            b.floppySpecifyRemaining -= 1
            return
        }
        if var collected = b.floppyConfigureBytes {
            if collected.count == 2, v != 0 { throw MachineError.unmapped(a, write: true) }
            collected.append(v)
            guard collected.count == 3 else {
                b.floppyConfigureBytes = collected
                return
            }
            if collected[1] & 0x10 != 0 { b.floppyPollDeadline = nil }
            b.floppyConfigureBytes = nil
            return
        }
        switch v {
        case 0x03: b.floppySpecifyRemaining = 2
        case 0x12: b.floppyPerpendicularPending = true
        case 0x13: b.floppyConfigureBytes = []
        default: throw MachineError.unmapped(a, write: true)
        }
    }

    private static func abandonCommand(_ b: inout BoardRegisters) {
        b.floppyConfigureBytes = nil
        b.floppySpecifyRemaining = 0
        b.floppyPerpendicularPending = false
        lowerInterrupt(&b)
    }

    private static func lowerInterrupt(_ b: inout BoardRegisters) {
        b.floppyInterruptPending = false
        b.interruptStatus &= ~0x80
    }
}
