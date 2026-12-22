// The NCR 53C90A SCSI controller of NeXT's boards, and NeXT's two registers beside it.
//
// This file is the chip as the guest and the DMA channel see it: its registers, what a command
// sets going, and the transfer in progress. ChipCommand.swift is the command set, ByteQueue.swift
// the FIFO, and Nexus.swift the target on the bus.
//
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
            func hex(_ value: UInt8) -> String { "$" + String(value, radix: 16, uppercase: true) }
            switch self {
            case let .command(value): return "Unimplemented ESP command " + hex(value)
            case let .overlap(value): return "Unimplemented ESP command " + hex(value) + " behind one still executing"
            case let .message(value): return "Unimplemented ESP message " + hex(value)
            }
        }
    }
    public static let interrupt: UInt32 = 0x0000_1000

    /// The register an address names: 0-15 are the chip's, $20 and $21 the board's.
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0201_4000
        return offset < 16 || offset == 0x20 || offset == 0x21 ? offset : nil
    }

    /// The interrupt register (manual, "Interrupt Register").
    private struct Causes: OptionSet {
        let rawValue: UInt8
        static let busReset = Causes(rawValue: 0x80), illegalCommand = Causes(rawValue: 0x40)
        static let disconnect = Causes(rawValue: 0x20), busService = Causes(rawValue: 0x10)
        static let functionComplete = Causes(rawValue: 0x08)
    }

    /// The status register's bits above the phase (manual, "Status Register").
    private struct Status: OptionSet {
        let rawValue: UInt8
        static let interrupt = Status(rawValue: 0x80), grossError = Status(rawValue: 0x40)
        static let terminalCount = Status(rawValue: 0x10)
    }

    /// The board's control register (NetBSD espreg.h, ESP_DCTL).
    private struct Control: OptionSet {
        let rawValue: UInt8
        static let passInterrupt = Control(rawValue: 0x20), dma = Control(rawValue: 0x10)
        static let flushChannel = Control(rawValue: 0x04), resetChip = Control(rawValue: 0x02)
    }

    /// A command that takes time.
    private enum Activity: Equatable {
        case none
        /// Nobody has answered; the microseconds left before the chip gives up.
        case selecting(Int)
        case receiving, sending
    }

    /// What a chip reset clears. The transfer count, the counter, the destination and the
    /// time-out live through it.
    private struct Volatile {
        var fifo = ByteQueue()
        var command: UInt8 = 0
        var status: Status = []
        var causes: Causes = []
        var step: UInt8 = 0
        var configuration1: UInt8 = 0
        var configuration2: UInt8 = 0
    }

    private var chip = Volatile()
    private var transferCount: UInt16 = 0
    private var counter = 0
    private var destination: UInt8 = 0
    private var timeout: UInt8 = 0
    private var activity = Activity.none { didSet { noteChannelWork() } }

    private var control: Control = []
    private var state: UInt8 = 0
    private var flushIsAsked = false { didSet { noteChannelWork() } }

    /// The devices with IDs 0 to 6, and the one that answered the last selection.
    private var targets = [SCSITarget?](repeating: nil, count: 7)
    private var nexus: Nexus?

    public init(targets: [Int: SCSITarget] = [:]) {
        for (id, target) in targets { self[target: id] = target }
    }

    public subscript(target id: Int) -> SCSITarget? {
        get { targets.indices.contains(id) ? targets[id] : nil }
        set { if targets.indices.contains(id) { targets[id] = newValue } }
    }

    /// The board's reset: the chip and the board's two registers as at power-on, the targets reset.
    public mutating func reset(interrupts: inout UInt32) {
        leaveBus()
        var fresh = ESP()
        fresh.targets = targets
        fresh.resetTargets()
        self = fresh
        interrupts &= ~Self.interrupt
    }

    // MARK: Registers

    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        guard let register = Self.register(address) else { throw BusError(address: address, write: false) }
        switch register {
        case 0: return UInt8(truncatingIfNeeded: counter)
        case 1: return UInt8(truncatingIfNeeded: counter >> 8)
        case 2: return chip.fifo.pop() ?? 0
        case 3: return chip.command
        case 4: return chip.status.rawValue | (nexus?.phase.rawValue ?? 0)
        case 5: return takeCauses(&interrupts)
        case 6: return chip.step
        case 7: return chip.step << 5 | UInt8(chip.fifo.count)
        case 8: return chip.configuration1
        case 11: return chip.configuration2
        case 0x20: return control.rawValue
        case 0x21: return state
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        guard let register = Self.register(address) else { throw BusError(address: address, write: true) }
        switch register {
        case 0: transferCount = transferCount & 0xFF00 | UInt16(value)
        case 1: transferCount = transferCount & 0x00FF | UInt16(value) << 8
        case 2: load(value)
        case 3: try execute(value, &interrupts)
        case 4: destination = value
        case 5: timeout = value
        case 8: chip.configuration1 = value
        case 11: chip.configuration2 = value
        case 0x20:
            control = Control(rawValue: value)
            if control.contains(.flushChannel) { flushIsAsked = true }
            if control.contains(.resetChip) { resetChip() }
            showInterrupt(&interrupts)
        case 0x21: state = value
        default: break
        }
    }

    /// A byte into the FIFO. A seventeenth replaces the sixteenth: gross error.
    private mutating func load(_ byte: UInt8) {
        if !chip.fifo.push(byte) { chip.status.insert(.grossError) }
    }

    // MARK: Interrupts

    private mutating func signal(_ causes: Causes, _ interrupts: inout UInt32) {
        chip.causes.formUnion(causes)
        chip.status.insert(.interrupt)
        showInterrupt(&interrupts)
    }

    /// Reading the interrupt register with the interrupt asserted releases it, and clears the
    /// causes, gross error and the sequence step.
    private mutating func takeCauses(_ interrupts: inout UInt32) -> UInt8 {
        let causes = chip.causes
        if chip.status.contains(.interrupt) {
            chip.status.subtract([.interrupt, .grossError])
            chip.causes = []
            chip.step = 0
            showInterrupt(&interrupts)
        }
        return causes.rawValue
    }

    /// The board's interrupt is the chip's, for as long as the board passes it on.
    private func showInterrupt(_ interrupts: inout UInt32) {
        if chip.status.contains(.interrupt) && control.contains(.passInterrupt) {
            interrupts |= Self.interrupt
        } else {
            interrupts &= ~Self.interrupt
        }
    }

    // MARK: Commands

    private mutating func execute(_ value: UInt8, _ interrupts: inout UInt32) throws {
        let command = ChipCommand(code: value & 0x7F), dma = value & 0x80 != 0
        // The two resets act at once, whatever else is going on.
        switch command {
        case .resetChip:
            resetChip()
            return showInterrupt(&interrupts)
        case .resetBus: return resetBus(&interrupts)
        default: break
        }
        guard activity == .none else { throw Unsupported.overlap(value) }
        chip.command = value
        if dma {
            counter = transferCount == 0 ? 65_536 : Int(transferCount)
            chip.status.remove(.terminalCount)
        }
        guard command.isLegal(withTargetOnBus: nexus != nil) else { return finish(.illegalCommand, &interrupts) }

        switch (command, nexus?.phase, dma) {
        case (.nothing, _, _), (.enableSelection, _, _): break   // no other initiator is on this bus
        case (.flushFIFO, _, _): chip.fifo.empty()
        case let (.select(withAttention), _, false): try select(withAttention: withAttention, &interrupts)
        case (.transfer, .dataIn, true): activity = .receiving
        case (.transfer, .dataOut, true): activity = .sending
        case (.transfer, .dataIn, false):
            // Without DMA a byte goes to the FIFO, and every byte is an interrupt.
            if let byte = nexus?.nextByte() { load(byte) }
            endTransfer(in: .dataIn, &interrupts)
        case (.pad, .dataIn, true):
            // Bytes are taken from the target and dropped.
            spend(nexus?.skip(atMost: counter) ?? 0)
            endTransfer(in: .dataIn, &interrupts)
        case (.pad, .dataOut, true):
            // Null bytes go to the target.
            while counter > 0, send(.zero, count: 16) > 0 {}
            endTransfer(in: .dataOut, &interrupts)
        case (.complete, .status, false):
            // The status byte, then the message byte (COMMAND COMPLETE); the acknowledge of the
            // message is held.
            load(nexus?.status ?? 0)
            load(0)
            nexus?.isAcknowledgeHeld = true
            finish(.functionComplete, &interrupts)
        case (.acceptMessage, .messageIn, false):
            // The acknowledge is let go and the target leaves the bus.
            leaveBus()
            finish(.disconnect, &interrupts)
        default: throw Unsupported.command(value)
        }
    }

    /// The command is over: its register is cleared, and the chip says why.
    private mutating func finish(_ causes: Causes, _ interrupts: inout UInt32) {
        chip.command = 0
        signal(causes, &interrupts)
    }

    private mutating func select(withAttention: Bool, _ interrupts: inout UInt32) throws {
        let id = Int(destination & 7)
        chip.step = 0
        guard id != Int(chip.configuration1 & 7), self[target: id] != nil else {
            // Time-out = register value x 8192 x conversion factor clocks, and the clock is the
            // factor's own (5 MHz a unit), so the factor falls out.
            let microseconds = Int(timeout) * 8192 / 5
            if microseconds > 0 { activity = .selecting(microseconds) } else { finish(.disconnect, &interrupts) }
            return
        }
        var bytes = chip.fifo.popAll()
        if withAttention {
            guard let message = bytes.first, message & 0x80 != 0 else { throw Unsupported.message(bytes.first ?? 0) }
            bytes.removeFirst()
            // The message names the logical unit; the target here reads it in the command.
            if bytes.count > 1 { bytes[1] = bytes[1] & 0x1F | (message & 7) << 5 }
        }
        if let reply = targets[id]?.execute(bytes), let target = targets[id] {
            nexus = Nexus(id: id, target: target, reply: reply)
        }
        chip.step = 4
        finish([.functionComplete, .busService], &interrupts)
    }

    /// The target leaves the bus, and whatever was going on ends. Whole blocks a transfer cut
    /// short had already sent are kept.
    private mutating func leaveBus() {
        if let id = nexus?.id { nexus?.passOn(to: &targets[id]) }
        nexus = nil
        activity = .none
    }

    /// Reset chip, and the board's reset bit: the chip as at power-on, off the bus.
    private mutating func resetChip() {
        leaveBus()
        chip = Volatile()
    }

    /// Reset SCSI bus: every target is reset and the chip is off the bus. The chip sees its own
    /// reset and interrupts for it, unless configuration 1 says not to report resets: then the
    /// interrupt register keeps no trace of it (CLEANROOM_SPEC.md, 4.3).
    private mutating func resetBus(_ interrupts: inout UInt32) {
        leaveBus()
        resetTargets()
        chip.command = 0
        if chip.configuration1 & 0x40 == 0 { signal(.busReset, &interrupts) }
    }

    private mutating func resetTargets() {
        for id in targets.indices { targets[id]?.reset() }
    }

    // MARK: Transfers

    private mutating func spend(_ bytes: Int) {
        counter -= bytes
        if counter == 0 { chip.status.insert(.terminalCount) }
    }

    /// Bytes to the target, no more than the count allows; answers how many went.
    private mutating func send(_ bytes: SIMD16<UInt8>, count: Int) -> Int {
        guard let id = nexus?.id else { return 0 }
        let sent = nexus?.take(bytes, count: min(count, counter), for: &targets[id]) ?? 0
        if sent > 0 { spend(sent) }
        return sent
    }

    /// The target is asking for the next thing. If that is another phase, the command register
    /// is cleared.
    private mutating func endTransfer(in phase: Nexus.Phase, _ interrupts: inout UInt32) {
        if nexus?.phase != phase { chip.command = 0 }
        signal(.busService, &interrupts)
    }

    // MARK: The DMA channel's side

    /// Kept beside what it is made from: the machine asks before every stretch of instructions.
    @usableFromInline private(set) var hasChannelWork = false
    private mutating func noteChannelWork() {
        hasChannelWork = flushIsAsked || activity == .receiving || activity == .sending
    }

    /// Nothing for the SCSI DMA channel to do on the chip's account.
    @inlinable public var dmaIdle: Bool { !hasChannelWork }
    /// A transfer to the target is executing.
    public var dmaSending: Bool { activity == .sending }
    /// The board lets the chip's DMA requests through.
    public var dmaEnabled: Bool { control.contains(.dma) }
    /// Whether the board was asked, since last asked here, to flush the channel to memory.
    public mutating func takeFlushRequest() -> Bool {
        guard flushIsAsked else { return false }
        flushIsAsked = false
        return true
    }

    /// The next bytes of a transfer from the target, for memory: sixteen at most, and those past
    /// `count` mean nothing.
    public mutating func dmaIn(atMost limit: Int) -> (bytes: SIMD16<UInt8>, count: Int) {
        guard activity == .receiving, dmaEnabled, counter > 0,
              let next = nexus?.nextBytes(atMost: min(limit, counter)), next.count > 0 else { return (.zero, 0) }
        spend(next.count)
        return next
    }

    /// The next byte of a transfer from the target, for memory.
    public mutating func dmaIn() -> UInt8? {
        let next = dmaIn(atMost: 1)
        return next.count == 0 ? nil : next.bytes[0]
    }

    /// The first `count` bytes of memory for a transfer to the target; answers how many the chip
    /// took.
    public mutating func dmaOut(_ bytes: SIMD16<UInt8>, count: Int) -> Int {
        activity == .sending ? send(bytes, count: count) : 0
    }

    /// A byte of memory for a transfer to the target; false when the chip takes no more.
    public mutating func dmaOut(_ byte: UInt8) -> Bool {
        dmaOut(SIMD16(repeating: byte), count: 1) == 1
    }

    /// After the channel has had its turn: a transfer whose count has run out, or whose target
    /// has gone on to another phase, is over.
    public mutating func dmaPassed(interrupts: inout UInt32) {
        let phase: Nexus.Phase
        switch activity {
        case .receiving: phase = .dataIn
        case .sending: phase = .dataOut
        default: return
        }
        guard counter == 0 || nexus?.phase != phase else { return }
        activity = .none
        endTransfer(in: phase, &interrupts)
    }

    // MARK: Time

    /// Microseconds left of a selection nobody has answered.
    public var selectionRemaining: Int {
        if case let .selecting(microseconds) = activity { return microseconds }
        return 0
    }

    public mutating func advanceMicrosecond(interrupts: inout UInt32) {
        guard case let .selecting(microseconds) = activity else { return }
        if microseconds > 1 {
            activity = .selecting(microseconds - 1)
        } else {
            activity = .none
            finish(.disconnect, &interrupts)
        }
    }

    /// Several microseconds, fewer than what remains of a selection.
    public mutating func pass(quietMicroseconds count: Int) {
        if case let .selecting(microseconds) = activity { activity = .selecting(microseconds - count) }
    }
}
