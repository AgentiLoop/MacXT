// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import SCSITargetKit
/// NCR53C90/53C90A SCSI controller ("ESP") at $02014000 and its DMA control/FIFO status
/// bytes at $02014020/$02014021, with image targets at SCSI IDs 0–6.
/// NetBSD's next68k/include/cpu.h documents the controller at $02014000 (NEXT_P_SCSI) and
/// its DMA CSR at $02000010; NCR's own 53C90 data sheet is not held by this project, so
/// what is modelled is the subset NeXTSTEP's driver and the ROM exercise, each behaviour
/// pinned by a test. Absent-target selection uses the programmed timeout; other
/// interrupts are immediate. PIO selection, one-byte transfer information and
/// status/message completion are the initiator path that software uses. DATA IN and
/// DATA OUT DMA are serviced by the board once per bus tick; PIO DATA OUT and DMA
/// selection are never reached by it and throw rather than invent behaviour.
public struct ESP {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8)
        case identify(UInt8)
        public var description: String {
            switch self {
            case .command(let value):
                return "Unimplemented ESP command $" + String(value, radix: 16, uppercase: true)
            case .identify(let value):
                return "Unimplemented ESP message $" + String(value, radix: 16, uppercase: true)
            }
        }
    }

    // Interrupt status bit, named in NetBSD's next68k/include/cpu.h.
    public static let interrupt: UInt32 = 0x0000_1000

    // Status register bits and interrupt-status bits, as the driver reads them.
    private static let statusTC: UInt8 = 0x10, statusErrors: UInt8 = 0x68, statusInt: UInt8 = 0x80
    private static let intDisconnect: UInt8 = 0x20, intIllegal: UInt8 = 0x40, intBusReset: UInt8 = 0x80
    private static let phaseStatus: UInt8 = 3

    /// Offset 0–$F or $20–$21 for addresses that decode to the SCSI block.
    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000..<0x0201_6000).contains(address) else { return nil }
        let decoded = ((address - 0x0200_0000) & 0x1_E12F) - 0x1_4000
        return decoded <= 0x0F || decoded == 0x20 || decoded == 0x21 ? decoded : nil
    }

    /// The 68030 Computer has the NCR53C90; 68040 boards the NCR53C90A.
    private let is53C90A: Bool
    private var targets = [SCSITarget?](repeating: nil, count: 8)
    private var selected = 0
    private var target: SCSITarget? {
        get { targets[selected] }
        set { targets[selected] = newValue }
    }
    /// The device at SCSI ID `id`. Set it to change the disc in a drive: a command already
    /// under way keeps the data it was answered with.
    public subscript(target id: Int) -> SCSITarget? {
        get { targets.indices.contains(id) ? targets[id] : nil }
        set { if (0..<7).contains(id) { targets[id] = newValue } }
    }

    private var reply: SCSITarget.Reply?
    private var dataOffset = 0
    // DATA OUT: the block being assembled and the bytes the target still expects.
    private var dataOut: [UInt8] = []
    private var dataOutRemaining = 0
    private var dmaActive = false
    private var dmaOut = false
    private var dmaDrainPending = false
    private var flushPending = false
    private var selectionMicroseconds = 0

    public mutating func advanceMicrosecond(interrupts: inout UInt32) {
        guard selectionMicroseconds > 0 else { return }
        selectionMicroseconds -= 1
        if selectionMicroseconds == 0 { raiseInterrupt(&interrupts) }
    }

    /// Microseconds until the selection timeout fires; 0 when none is running.
    public var selectionRemaining: Int { selectionMicroseconds }

    /// `count` microseconds in which the selection timeout, if running, does not fire.
    public mutating func pass(quietMicroseconds count: Int) {
        if selectionMicroseconds > 0 { selectionMicroseconds -= count }
    }

    /// True while no transfer, FIFO drain or flush waits for the per-instruction DMA service.
    public var dmaIdle: Bool { !dmaActive && !dmaDrainPending && !flushPending }

    public mutating func takeDMAFlush() -> Bool {
        defer { flushPending = false }
        return flushPending
    }

    /// Count decrements on device consumption, not on the later RAM write.
    private mutating func transferByte() -> UInt8? {
        guard dmaActive, counter > 0,
              phase == 1, let reply, dataOffset < reply.data.count else { return nil }
        let byte = reply.data[reply.data.startIndex + dataOffset]
        dataOffset += 1
        counter -= 1
        if dataOffset == reply.data.count { phase = Self.phaseStatus }
        return byte
    }

    public mutating func dmaByte() -> UInt8? {
        guard dmaControl & 0x10 != 0 else { return nil }
        // Bytes already prefetched into the ESP FIFO have already consumed count.
        if !fifo.isEmpty && dmaDrainPending {
            let byte = fifo.removeFirst()
            if fifo.isEmpty && !dmaActive { dmaDrainPending = false }
            return byte
        }
        return transferByte()
    }

    /// The target stores each block as it completes.
    private mutating func deviceReceive(_ byte: UInt8) {
        dataOut.append(byte)
        dataOutRemaining -= 1
        guard let blockSize = target?.blockSize else {
            reply?.status = 2
            dataOutRemaining = 0
            phase = Self.phaseStatus
            return
        }
        guard dataOut.count == blockSize else { return }
        let block = dataOut
        if target?.write(block) != true {
            reply?.status = 2
            dataOutRemaining = 0
        }
        dataOut.removeAll(keepingCapacity: true)
        if dataOutRemaining == 0 { phase = Self.phaseStatus }
    }

    /// True while a DMA transfer information command moves DATA OUT.
    public var dmaWrites: Bool { dmaActive && dmaOut }

    /// Bytes the CPU put in the FIFO go to the device first. Returns
    /// whether the board's DMA channel then supplies more (DMA mode on).
    public mutating func dmaWritePrologue() -> Bool {
        while !fifo.isEmpty, counter > 0, phase == 0 {
            counter -= 1
            deviceReceive(fifo.removeFirst())
        }
        return dmaControl & 0x10 != 0
    }

    /// Hands one DMA byte to the device if it takes one.
    public mutating func dmaAccept(_ byte: UInt8) -> Bool {
        guard dmaWrites, counter > 0, phase == 0 else { return false }
        counter -= 1
        deviceReceive(byte)
        return true
    }

    public mutating func dmaServiceComplete(filledBurst: Bool, interrupts: inout UInt32) {
        // A DMA-bit command can run through the CPU-visible FIFO while the board
        // DMA mode is off. The ROM uses this path.
        if dmaControl & 0x10 == 0 {
            while fifo.count < 16, let byte = transferByte() { fifo.append(byte) }
        }
        if filledBurst {
            // This status-state toggle is a guess, not hardware evidence.
            dmaStatus = (dmaStatus & 0x3F) | (dmaStatus & 0xC0 == 0x40 ? 0xC0 : 0x40)
        }
        guard dmaActive, counter == 0 || phase != (dmaOut ? 0 : 1) else { return }
        dmaActive = false
        dmaOut = false
        if fifo.isEmpty { dmaDrainPending = false }
        if counter == 0 { status |= Self.statusTC } else { clearCommand() }
        interruptStatus = 0x10
        raiseInterrupt(&interrupts)
    }

    private var dmaControl: UInt8 = 0
    private var dmaStatus: UInt8 = 0
    private var transferCountWrite: (low: UInt8, high: UInt8) = (0, 0)
    private var counter: UInt32 = 0
    private var fifo: [UInt8] = []
    private var command: (current: UInt8, next: UInt8) = (0, 0)
    private var inProgress = false
    private var waiting = false
    private var status: UInt8 = 0
    private var phase: UInt8 = 0
    private var selectBusID: UInt8 = 0
    private var interruptStatus: UInt8 = 0
    private var sequenceStep: UInt8 = 0
    private var configuration: UInt8 = 0
    // Timeout and clock conversion schedule absent-target selection. Sync period,
    // sync offset and test remain stored without transfer-timing effects.
    private var timing = [UInt8](repeating: 0, count: 5)
    // Clock conversion, test and, on the 53C90A, configuration 2 read back the last byte
    // written to them and are not cleared by reset.
    private var latched = [UInt8](repeating: 0, count: 3)

    /// `targets` maps SCSI IDs 0–6 to their devices; the initiator takes ID 7.
    public init(is53C90A: Bool, targets: [Int: SCSITarget] = [:]) {
        self.is53C90A = is53C90A
        for (id, target) in targets where (0..<7).contains(id) { self.targets[id] = target }
        var ignored: UInt32 = 0
        hardReset(interrupts: &ignored)
    }

    /// A chip reset leaves the DMA control and status bytes alone.
    public mutating func reset(interrupts: inout UInt32) {
        resetTargets()
        hardReset(interrupts: &interrupts)
    }

    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        guard let register = Self.register(address) else { throw BusError(address: address, write: false) }
        switch register {
        case 0x00: return UInt8(truncatingIfNeeded: counter)
        case 0x01: return UInt8(truncatingIfNeeded: counter >> 8)
        case 0x02:
            if !fifo.isEmpty {
                let byte = fifo.removeFirst()
                if fifo.isEmpty && !dmaActive { dmaDrainPending = false }
                return byte
            }
            if dmaControl & 0x10 == 0, let byte = transferByte() {
                dmaServiceComplete(filledBurst: false, interrupts: &interrupts)
                return byte
            }
            return 0
        case 0x03: return command.current
        case 0x04: return (status & 0xF8) | (phase & 7)
        case 0x05:
            let value = interruptStatus
            if status & Self.statusInt != 0 {
                interruptStatus = 0
                status &= ~Self.statusErrors
                try lowerInterrupt(&interrupts)
            }
            return value
        case 0x06: return sequenceStep
        case 0x07: return UInt8(fifo.count)
        case 0x08: return configuration
        case 0x09, 0x0A: return latched[Int(register - 9)]
        case 0x0B: return is53C90A ? latched[2] : 0 // 0 reports the older chip
        case 0x20: return dmaControl
        case 0x21: return dmaStatus
        default: return 0x01 // $0C–$0F, "confirmed for 0x0201400c"
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        guard let register = Self.register(address) else { throw BusError(address: address, write: true) }
        switch register {
        case 0x00: transferCountWrite.low = value
        case 0x01: transferCountWrite.high = value
        case 0x02:
            if fifo.count == 16 { fifo[15] = value; status |= 0x40 } else { fifo.append(value) }
        case 0x03: try writeCommand(value, interrupts: &interrupts)
        case 0x04: selectBusID = value
        case 0x05, 0x06, 0x07: timing[Int(register - 5)] = value
        case 0x08: configuration = value
        case 0x09, 0x0A, 0x0B:
            let register = Int(register - 9)
            latched[register] = value
            if register < 2 { timing[3 + register] = value }
        case 0x20:
            dmaControl = value
            if value & 0x04 != 0 { flushPending = true }
            if value & 0x02 != 0 { hardReset(interrupts: &interrupts) }
            if value & 0x20 != 0 {
                if status & Self.statusInt != 0 { interrupts |= Self.interrupt }
            } else {
                interrupts &= ~Self.interrupt
            }
        case 0x21: dmaStatus = value
        default: break // $0C–$0F writes are ignored.
        }
    }

    // Dual-ranked command register.
    private mutating func writeCommand(_ value: UInt8, interrupts: inout UInt32) throws {
        if command.next & 0x7F == 0x02 && value & 0x7F != 0 {
            // A pending chip reset blocks other commands.
        } else {
            command.next = value
            if waiting { status |= 0x40 }
        }
        if command.next & 0x7F == 0x02 || command.next & 0x7F == 0x03 {
            try start(command.next, interrupts: &interrupts)
            return
        }
        if inProgress {
            waiting = true
        } else {
            command = (command.next, 0)
            try start(command.current, interrupts: &interrupts)
        }
    }

    private mutating func clearCommand() {
        command.current = 0
        if command.next & 0x7F != 0x02 {
            command.next = 0
            waiting = false
        }
    }

    private mutating func finishCommand(_ interrupts: inout UInt32) throws {
        inProgress = false
        if waiting {
            command = (command.next, 0)
            waiting = false
            try start(command.current, interrupts: &interrupts)
        }
    }

    private mutating func start(_ value: UInt8, interrupts: inout UInt32) throws {
        inProgress = true
        // Only disconnected and initiator states are supported, never target mode.
        let kind = value & 0x70
        if kind != 0 && (reply == nil ? kind != 0x40 : kind != 0x10) {
            illegal(&interrupts)
            return
        }
        if value & 0x80 != 0 {
            counter = UInt32(transferCountWrite.low) | UInt32(transferCountWrite.high) << 8
            if counter == 0 { counter = 0x10000 }
            status &= ~Self.statusTC
        }
        switch value & 0x7F {
        case 0x00: try finishCommand(&interrupts)                 // NOP
        case 0x01: fifo.removeAll(); try finishCommand(&interrupts) // flush FIFO
        case 0x02: hardReset(interrupts: &interrupts)
        case 0x03:                                                // SCSI bus reset
            resetTargets()
            softReset()
            if configuration & 0x40 == 0 {
                interruptStatus = Self.intBusReset
                phase = 0
                raiseInterrupt(&interrupts)
            } else {
                try finishCommand(&interrupts)
            }
        case 0x41, 0x42:                                          // select (with ATN)
            sequenceStep = 0
            // No device at that ID, or the initiator's own ID.
            guard targets[Int(selectBusID & 7)] != nil, selectBusID & 7 != configuration & 7 else {
                phase = Self.phaseStatus
                interruptStatus = Self.intDisconnect
                clearCommand()
                // A fixed 20 MHz controller clock, truncated to microseconds.
                selectionMicroseconds = Int(timing[0]) * 8192 * Int(timing[3]) / 20
                if selectionMicroseconds == 0 { raiseInterrupt(&interrupts) }
                return
            }
            guard value & 0x80 == 0 else { throw Unsupported.command(value) }
            var cdb = fifo
            if value & 0x7F == 0x42 {
                let identify = cdb.isEmpty ? 0 : cdb.removeFirst()
                // IDENTIFY may permit disconnect, but only its LUN affects this target.
                guard identify & 0xB8 == 0x80 else { throw Unsupported.identify(identify) }
                if cdb.count > 1 { cdb[1] = (cdb[1] & 0x1F) | (identify & 7) << 5 }
            }
            fifo.removeAll()
            selected = Int(selectBusID & 7)
            guard let response = target?.execute(cdb) else { illegal(&interrupts); return }
            reply = response
            dataOffset = 0
            dataOut.removeAll(keepingCapacity: true)
            dataOutRemaining = response.dataOut
            phase = dataOutRemaining > 0 ? 0 : response.data.isEmpty ? Self.phaseStatus : 1
            sequenceStep = 4
            interruptStatus = 0x18 // bus service and function complete
            clearCommand()
            raiseInterrupt(&interrupts)
        case 0x10:                                               // transfer information
            if phase == 0, reply != nil, dataOutRemaining > 0 {
                // DATA OUT without the DMA bit is never asked for by this software.
                guard value & 0x80 != 0 else { throw Unsupported.command(value) }
                dmaActive = true
                dmaOut = true
                return
            }
            guard phase == 1, let reply, dataOffset < reply.data.count else {
                illegal(&interrupts)
                return
            }
            if value & 0x80 != 0 {
                dmaActive = true
                dmaDrainPending = true
                return
            }
            guard fifo.count < 16 else {
                status |= 0x40
                illegal(&interrupts)
                return
            }
            fifo.append(reply.data[reply.data.startIndex + dataOffset])
            dataOffset += 1
            if dataOffset == reply.data.count { phase = Self.phaseStatus }
            // PIO does not use/decrement the DMA transfer counter.
            interruptStatus = 0x10
            raiseInterrupt(&interrupts)
        case 0x18:                                               // transfer pad
            guard let reply, phase == 1 || (phase == 0 && dataOutRemaining > 0) else { illegal(&interrupts); return }
            // Transfer pad: discard DATA IN bytes or send
            // zeros as DATA OUT without touching the FIFO or DMA memory, stopping at
            // count or phase.
            if phase == 0 {
                while phase == 0, counter > 0 {
                    counter -= 1
                    deviceReceive(0)
                }
            } else {
                let discarded = min(Int(counter), reply.data.count - dataOffset)
                dataOffset += discarded
                counter -= UInt32(discarded)
                if dataOffset == reply.data.count { phase = Self.phaseStatus }
            }
            if counter == 0 { status |= Self.statusTC } else { clearCommand() }
            interruptStatus = 0x10
            raiseInterrupt(&interrupts)
        case 0x11:                                               // initiator command complete
            guard value & 0x80 == 0 else { throw Unsupported.command(value) }
            guard phase == Self.phaseStatus, fifo.count <= 14, let reply else {
                illegal(&interrupts)
                return
            }
            fifo.append(contentsOf: [reply.status, reply.message])
            phase = 7
            interruptStatus = 0x08
            raiseInterrupt(&interrupts)
        case 0x12:                                               // message accepted
            guard phase == 7 else { illegal(&interrupts); return }
            reply = nil
            dataOffset = 0
            dataOutRemaining = 0
            phase = 0
            interruptStatus = Self.intDisconnect
            raiseInterrupt(&interrupts)
        case 0x44: try finishCommand(&interrupts)                 // enable selection
        case 0x40, 0x43, 0x45: throw Unsupported.command(value)
        default: illegal(&interrupts)
        }
    }

    private mutating func illegal(_ interrupts: inout UInt32) {
        clearCommand()
        interruptStatus |= Self.intIllegal
        raiseInterrupt(&interrupts)
    }

    private mutating func raiseInterrupt(_ interrupts: inout UInt32) {
        guard status & Self.statusInt == 0 else { return }
        status |= Self.statusInt
        if dmaControl & 0x20 != 0 { interrupts |= Self.interrupt }
    }

    private mutating func lowerInterrupt(_ interrupts: inout UInt32) throws {
        guard status & Self.statusInt != 0 else { return }
        status &= ~Self.statusInt
        interrupts &= ~Self.interrupt
        try finishCommand(&interrupts)
    }

    private mutating func hardReset(interrupts: inout UInt32) {
        configuration &= 0x07
        fifo.removeAll()
        timing[1] = 0x05 // sync period
        timing[2] = 0    // sync offset
        timing[3] = 0x02 // clock conversion
        status &= ~(Self.statusInt | Self.statusErrors)
        interrupts &= ~Self.interrupt
        interruptStatus = 0
        softReset()
        // A chip reset stays in the second command rank, so the chip accepts only NOP
        // next; nothing else can be queued.
        inProgress = false
        waiting = false
    }

    private mutating func resetTargets() {
        for id in targets.indices { targets[id]?.reset() }
    }

    private mutating func softReset() {
        selectionMicroseconds = 0
        dmaActive = false
        dmaOut = false
        dataOutRemaining = 0
        dmaDrainPending = false
        flushPending = false
        reply = nil
        dataOffset = 0
        fifo.removeAll()
        status &= ~Self.statusTC
        counter = 0
        sequenceStep = 0
        clearCommand()
    }
}
