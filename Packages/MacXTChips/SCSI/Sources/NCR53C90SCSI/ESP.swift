// Manual: NCR 53C90A, 53C90B Advanced SCSI Controller data manual (NCR, 1989/1991): the register
//   set (transfer count 0-1, FIFO 2, command 3, status and destination ID 4, interrupt and
//   time-out 5, sequence step 6, FIFO flags 7, configuration 1 at 8, clock conversion 9,
//   configuration 2 at 11) and the command set. NeXT's two registers beside the chip, at $20
//   and $21: NetBSD sys/arch/next68k/dev/espreg.h. The address $02014000 and the interrupt
//   bit: NetBSD sys/arch/next68k/include/cpu.h.
// Which of the manual's commands are modelled, what the guests were measured to use, and what
//   is assumed: this module's CLEANROOM_SPEC.md, Part 4.

import Foundation
import SCSITargetKit

/// The 53C90A as the one initiator on a SCSI bus whose other devices are `SCSITarget`s, with
/// the two registers NeXT's board puts beside it.
public struct ESP {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    /// Where the module stops instead of guessing.
    public enum Unsupported: Error, CustomStringConvertible {
        /// A command of the manual's that no guest was seen to give, or to give in this phase.
        case command(UInt8)
        /// A command given while the one before it was still executing.
        case overlap(UInt8)
        /// A first byte for a selected target that is not an IDENTIFY message.
        case message(UInt8)
        public var description: String {
            switch self {
            case let .command(value): return "Unimplemented ESP command $" + String(value, radix: 16, uppercase: true)
            case let .overlap(value): return "Unimplemented ESP command $" + String(value, radix: 16, uppercase: true) + " behind one still executing"
            case let .message(value): return "Unimplemented ESP message $" + String(value, radix: 16, uppercase: true)
            }
        }
    }
    public static let interrupt: UInt32 = 0x0000_1000

    /// The register an address names: 0-15 are the chip's, $20 and $21 the board's.
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0201_4000
        return offset < 16 || offset == 0x20 || offset == 0x21 ? offset : nil
    }

    // Interrupt register bits (manual, "Interrupt Register").
    private static let busResetSeen: UInt8 = 0x80, illegalCommand: UInt8 = 0x40, disconnect: UInt8 = 0x20
    private static let busService: UInt8 = 0x10, functionComplete: UInt8 = 0x08
    // The board's control register (NetBSD espreg.h, ESP_DCTL).
    private static let lineEnable: UInt8 = 0x20, dmaMode: UInt8 = 0x10, flushChannel: UInt8 = 0x04, chipReset: UInt8 = 0x02

    /// The information phases a target here goes through, as the status register's low bits.
    private enum Phase: UInt8 { case dataOut = 0, dataIn = 1, status = 3, messageIn = 7 }
    private enum Work { case none, selecting, receiving, sending }

    private var devices: [Int: SCSITarget]

    // The chip's registers.
    private var count: UInt16 = 0
    private var counter = 0
    private var fifo: [UInt8] = []
    private var command: UInt8 = 0
    private var destination: UInt8 = 0
    private var timeout: UInt8 = 0
    private var causes: UInt8 = 0
    private var asserted = false
    private var grossError = false
    private var terminalCount = false
    private var step: UInt8 = 0
    private var config1: UInt8 = 0
    private var config2: UInt8 = 0
    private var work = Work.none

    // The board's registers.
    private var control: UInt8 = 0
    private var state: UInt8 = 0
    private var flushRequested = false

    // The target that answered the last selection, and where its command stands.
    private var answering: Int?
    private var inbound: [UInt8] = []
    private var taken = 0
    private var owed = 0
    private var gathered: [UInt8] = []
    private var blockBytes = 0
    private var ending: UInt8 = 0
    private var acknowledgeHeld = false

    /// Microseconds left of a selection nobody has answered.
    public private(set) var selectionRemaining = 0

    public init(targets: [Int: SCSITarget] = [:]) {
        devices = targets.filter { (0...6).contains($0.key) }
    }
    public subscript(target id: Int) -> SCSITarget? {
        get { (0...6).contains(id) ? devices[id] : nil }
        set { if (0...6).contains(id) { devices[id] = newValue } }
    }

    /// The board's reset: the chip and the board's two registers as at power-on, the targets reset.
    public mutating func reset(interrupts: inout UInt32) {
        writeGatheredBlocks()
        var fresh = ESP(targets: devices)
        for id in fresh.devices.keys { fresh.devices[id]?.reset() }
        self = fresh
        interrupts &= ~Self.interrupt
    }

    private var phase: Phase? {
        guard answering != nil else { return nil }
        if owed > 0 { return .dataOut }
        if taken < inbound.count { return .dataIn }
        return acknowledgeHeld ? .messageIn : .status
    }

    // MARK: Registers

    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        guard let register = Self.register(address) else { throw BusError(address: address, write: false) }
        switch register {
        case 0: return UInt8(truncatingIfNeeded: counter)
        case 1: return UInt8(truncatingIfNeeded: counter >> 8)
        case 2: return fifo.isEmpty ? 0 : fifo.removeFirst()
        case 3: return command
        case 4:
            return (asserted ? 0x80 : 0) | (grossError ? 0x40 : 0) | (terminalCount ? 0x10 : 0) | (phase?.rawValue ?? 0)
        case 5:
            // Reading with the interrupt asserted releases it and clears the causes, gross error
            // and the sequence step.
            let value = causes
            if asserted {
                asserted = false
                causes = 0
                grossError = false
                step = 0
                interrupts &= ~Self.interrupt
            }
            return value
        case 6: return step
        case 7: return step << 5 | UInt8(fifo.count)
        case 8: return config1
        case 11: return config2
        case 0x20: return control
        case 0x21: return state
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        guard let register = Self.register(address) else { throw BusError(address: address, write: true) }
        switch register {
        case 0: count = count & 0xFF00 | UInt16(value)
        case 1: count = count & 0x00FF | UInt16(value) << 8
        case 2: load(value)
        case 3: try execute(value, &interrupts)
        case 4: destination = value
        case 5: timeout = value
        case 8: config1 = value
        case 11: config2 = value
        case 0x20:
            control = value
            if value & Self.flushChannel != 0 { flushRequested = true }
            if value & Self.chipReset != 0 { resetChip(&interrupts) }
            if asserted && value & Self.lineEnable != 0 { interrupts |= Self.interrupt } else { interrupts &= ~Self.interrupt }
        case 0x21: state = value
        default: break
        }
    }

    /// A byte into the FIFO. A seventeenth byte replaces the sixteenth: gross error.
    private mutating func load(_ byte: UInt8) {
        if fifo.count < 16 { fifo.append(byte) } else {
            fifo[15] = byte
            grossError = true
        }
    }

    private mutating func signal(_ bits: UInt8, _ interrupts: inout UInt32) {
        causes |= bits
        asserted = true
        if control & Self.lineEnable != 0 { interrupts |= Self.interrupt }
    }

    // MARK: Commands

    private mutating func execute(_ value: UInt8, _ interrupts: inout UInt32) throws {
        let code = value & 0x7F, dma = value & 0x80 != 0
        // The two resets act at once, whatever else is going on.
        if code == 0x02 { return resetChip(&interrupts) }
        if code == 0x03 { return resetBus(&interrupts) }
        guard work == .none else { throw Unsupported.overlap(value) }
        command = value
        if dma {
            counter = count == 0 ? 65536 : Int(count)
            terminalCount = false
        }
        switch code {
        case 0x00, 0x07: break
        case 0x01: fifo.removeAll(keepingCapacity: true)
        case 0x40...0x46:
            // The disconnected state's commands.
            guard answering == nil else { return refuse(&interrupts) }
            switch code {
            case 0x44: break            // enable selection: no other initiator is on this bus
            case 0x41 where !dma, 0x42 where !dma: try select(identified: code == 0x42, &interrupts)
            default: throw Unsupported.command(value)
            }
        case 0x10, 0x11, 0x12, 0x18, 0x1A, 0x1B:
            // The initiator's commands.
            guard let before = phase else { return refuse(&interrupts) }
            switch (code, before, dma) {
            case (0x10, .dataIn, true): work = .receiving
            case (0x10, .dataOut, true): work = .sending
            case (0x10, .dataIn, false):
                // Without DMA a byte goes to the FIFO, and every byte is an interrupt.
                load(inbound[taken])
                taken += 1
                settle(from: before, &interrupts)
            case (0x18, .dataIn, true):
                // Pad: bytes are taken from the target and dropped.
                let dropped = min(counter, inbound.count - taken)
                taken += dropped
                spend(dropped)
                settle(from: before, &interrupts)
            case (0x18, .dataOut, true):
                // Pad: null bytes go to the target.
                while counter > 0 && owed > 0 {
                    spend(1)
                    deliver(0)
                }
                settle(from: before, &interrupts)
            case (0x11, .status, false):
                // Command complete: the status byte, then the message byte (COMMAND COMPLETE),
                // and the acknowledge of the message is held.
                load(ending)
                load(0)
                acknowledgeHeld = true
                command = 0
                signal(Self.functionComplete, &interrupts)
            case (0x12, .messageIn, false):
                // Message accepted: the acknowledge is let go and the target leaves the bus.
                disconnectBus()
                command = 0
                signal(Self.disconnect, &interrupts)
            default: throw Unsupported.command(value)
            }
        case 0x04: throw Unsupported.command(value)
        default:
            // Not a command, or one of the target state's: the chip here is never a target.
            refuse(&interrupts)
        }
    }

    private mutating func refuse(_ interrupts: inout UInt32) {
        command = 0
        signal(Self.illegalCommand, &interrupts)
    }

    /// The end of a transfer: the target is asking for the next thing. A changed phase clears
    /// the command register.
    private mutating func settle(from before: Phase, _ interrupts: inout UInt32) {
        if phase != before { command = 0 }
        signal(Self.busService, &interrupts)
    }

    private mutating func spend(_ bytes: Int) {
        counter -= bytes
        if counter == 0 { terminalCount = true }
    }

    private mutating func select(identified: Bool, _ interrupts: inout UInt32) throws {
        let id = Int(destination & 7)
        step = 0
        guard id != Int(config1 & 7), var target = devices[id] else {
            // Nobody answers: time-out = register value x 8192 x conversion factor clocks, and
            // the clock is the factor's own (5 MHz a unit), so the factor falls out.
            work = .selecting
            selectionRemaining = Int(timeout) * 8192 / 5
            if selectionRemaining == 0 { unanswered(&interrupts) }
            return
        }
        var bytes = fifo
        fifo.removeAll(keepingCapacity: true)
        if identified {
            guard let message = bytes.first, message & 0x80 != 0 else { throw Unsupported.message(bytes.first ?? 0) }
            bytes.removeFirst()
            // The message names the logical unit; the target here reads it in the command.
            if bytes.count > 1 { bytes[1] = bytes[1] & 0x1F | (message & 7) << 5 }
        }
        let reply = target.execute(bytes)
        devices[id] = target
        answering = id
        blockBytes = target.blockSize
        inbound = [UInt8](reply.data)
        taken = 0
        owed = reply.dataOut
        gathered.removeAll(keepingCapacity: true)
        ending = reply.status
        acknowledgeHeld = false
        step = 4
        command = 0
        signal(Self.functionComplete | Self.busService, &interrupts)
    }

    private mutating func unanswered(_ interrupts: inout UInt32) {
        work = .none
        selectionRemaining = 0
        command = 0
        signal(Self.disconnect, &interrupts)
    }

    /// Data-out bytes gathered before they go to the target in one host write: one write per
    /// transfer (the counter holds at most 64 KiB) instead of one per 512-byte block.
    private static let hostWriteBatchBytes = 65_536

    /// A data-out byte for the target, which takes whole blocks.
    private mutating func deliver(_ byte: UInt8) {
        gathered.append(byte)
        owed -= 1
        if owed == 0 || gathered.count >= Self.hostWriteBatchBytes { writeGatheredBlocks() }
    }

    /// Every whole block gathered so far, to the target in one write; a part block stays.
    /// A host write that fails ends the data with CHECK CONDITION, as one failed block did.
    private mutating func writeGatheredBlocks() {
        let wholeBlockBytes = blockBytes > 0 ? gathered.count - gathered.count % blockBytes : 0
        guard wholeBlockBytes > 0 else { return }
        if let id = answering, var target = devices[id] {
            let blocks = wholeBlockBytes == gathered.count ? gathered : Array(gathered[..<wholeBlockBytes])
            if !target.write(blocks) { refuseData() }
            devices[id] = target
        } else { refuseData() }
        if wholeBlockBytes == gathered.count { gathered.removeAll(keepingCapacity: true) } else { gathered.removeFirst(wholeBlockBytes) }
    }
    /// The target wants no more data and ends with CHECK CONDITION.
    private mutating func refuseData() {
        ending = 2
        owed = 0
    }

    private mutating func disconnectBus() {
        // Blocks a transfer cut short had already passed to the target are kept, as before
        // they were gathered into one write.
        writeGatheredBlocks()
        answering = nil
        inbound.removeAll(keepingCapacity: true)
        taken = 0
        owed = 0
        gathered.removeAll(keepingCapacity: true)
        acknowledgeHeld = false
        work = .none
        selectionRemaining = 0
    }

    /// Reset chip, and the board's reset bit: the chip as at power-on, off the bus. The transfer
    /// count, the counter, the destination and the time-out are not changed by a reset.
    private mutating func resetChip(_ interrupts: inout UInt32) {
        disconnectBus()
        fifo.removeAll(keepingCapacity: true)
        command = 0
        causes = 0
        asserted = false
        grossError = false
        terminalCount = false
        step = 0
        config1 = 0
        config2 = 0
        interrupts &= ~Self.interrupt
    }

    /// Reset SCSI bus: every target is reset and the chip is off the bus. The chip sees its own
    /// reset and interrupts for it, unless configuration 1 says not to report resets: then the
    /// interrupt register keeps no trace of it (CLEANROOM_SPEC.md, 4.3).
    private mutating func resetBus(_ interrupts: inout UInt32) {
        writeGatheredBlocks()
        for id in devices.keys { devices[id]?.reset() }
        disconnectBus()
        command = 0
        if config1 & 0x40 == 0 { signal(Self.busResetSeen, &interrupts) }
    }

    // MARK: The DMA channel's side

    /// Nothing for the SCSI DMA channel to do on the chip's account.
    public var dmaIdle: Bool { work != .receiving && work != .sending && !flushRequested }
    /// A transfer to the target is executing.
    public var dmaSending: Bool { work == .sending }
    /// The board lets the chip's DMA requests through.
    public var dmaEnabled: Bool { control & Self.dmaMode != 0 }
    /// Whether the board was asked, since last asked here, to flush the channel to memory.
    public mutating func takeFlushRequest() -> Bool {
        defer { flushRequested = false }
        return flushRequested
    }
    /// The next byte of a transfer from the target, for memory.
    public mutating func dmaIn() -> UInt8? {
        guard work == .receiving, control & Self.dmaMode != 0, counter > 0, taken < inbound.count else { return nil }
        let byte = inbound[taken]
        taken += 1
        spend(1)
        return byte
    }
    /// A byte of memory for a transfer to the target; false when the chip takes no more.
    public mutating func dmaOut(_ byte: UInt8) -> Bool {
        guard work == .sending, counter > 0, owed > 0 else { return false }
        spend(1)
        deliver(byte)
        return true
    }
    /// After the channel has had its turn: a transfer whose count has run out, or whose target
    /// has gone on to another phase, is over.
    public mutating func dmaPassed(interrupts: inout UInt32) {
        let moving: Phase
        switch work {
        case .receiving: moving = .dataIn
        case .sending: moving = .dataOut
        default: return
        }
        guard counter == 0 || phase != moving else { return }
        work = .none
        settle(from: moving, &interrupts)
    }

    // MARK: Time

    public mutating func advanceMicrosecond(interrupts: inout UInt32) {
        guard selectionRemaining > 0 else { return }
        selectionRemaining -= 1
        if selectionRemaining == 0 { unanswered(&interrupts) }
    }
    public mutating func pass(quietMicroseconds count: Int) {
        if selectionRemaining > 0 { selectionRemaining -= count }
    }
}
