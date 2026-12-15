import Foundation
import SCSITargetKit

/// NCR 53C90 / 53C90A SCSI controller ("ESP") at $02014000 as initiator ID 7, with the NeXT
/// board's SCSI DMA control ($02014020) and status ($02014021) bytes.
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
            case let .command(op): "Unimplemented ESP command $" + String(op, radix: 16, uppercase: true)
            case let .identify(msg): "Unimplemented ESP message $" + String(msg, radix: 16, uppercase: true)
            }
        }
    }

    public static let interrupt: UInt32 = 0x0000_1000

    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000 ..< 0x0201_6000).contains(address) else { return nil }
        let reg = address & 0x12F
        return reg <= 0x0F || reg == 0x20 || reg == 0x21 ? reg : nil
    }

    // MARK: Small parts

    /// Main status register bits that the chip itself sets.
    private struct Status: OptionSet {
        let rawValue: UInt8
        static let terminalCount = Status(rawValue: 0x10)
        static let grossError = Status(rawValue: 0x40)
        static let errors = Status(rawValue: 0x68)
        static let interrupt = Status(rawValue: 0x80)
    }

    /// Bus phases the model uses.
    private enum Phase: UInt8 {
        case dataOut = 0, dataIn = 1, status = 3, messageIn = 7
    }

    /// Interrupt status register values.
    private enum Cause {
        static let functionComplete: UInt8 = 0x08
        static let busService: UInt8 = 0x10
        static let disconnect: UInt8 = 0x20
        static let illegal: UInt8 = 0x40
        static let busReset: UInt8 = 0x80
    }

    private struct FIFO {
        static let depth = 16
        private var storage = SIMD16<UInt8>(repeating: 0)
        private var head = 0
        private(set) var count = 0
        var isEmpty: Bool { count == 0 }
        var isFull: Bool { count == Self.depth }
        var bytes: [UInt8] { (0..<count).map { storage[(head + $0) & 15] } }

        mutating func append(_ byte: UInt8) {
            storage[(head + count) & 15] = byte
            count += 1
        }

        mutating func replaceLast(_ byte: UInt8) {
            storage[(head + count - 1) & 15] = byte
        }

        mutating func pop() -> UInt8? {
            guard !isEmpty else { return nil }
            let byte = storage[head]
            head = (head + 1) & 15
            count -= 1
            return byte
        }
    }

    /// The dual-rank command register: one command running, one queued behind it.
    private struct CommandPair {
        var current: UInt8 = 0
        var next: UInt8 = 0
        var running = false
        var queued = false
        var resetPending: Bool { next & 0x7F == 0x02 }
    }

    /// The board's DMA control byte.
    private enum Control {
        static let chipReset: UInt8 = 0x02
        static let flush: UInt8 = 0x04
        static let dmaMode: UInt8 = 0x10
        static let interruptEnable: UInt8 = 0x20
    }

    // MARK: State

    private let is53C90A: Bool
    private var slots = [SCSITarget?](repeating: nil, count: 8)
    private var selected = 0
    private var reply: SCSITarget.Reply? { didSet { dataIn = reply.map { [UInt8]($0.data) } ?? [] } }
    /// The reply's DATA IN bytes as a plain array: read a byte at a time on every burst,
    /// where indexing `Data` through the optional reply cost the disk path measurably.
    private var dataIn: [UInt8] = []
    private var offset = 0
    private var block: [UInt8] = []
    /// The selected target's block size, taken at selection: asking the target for it
    /// on every DATA OUT byte copied the target out of its slot each time.
    private var selectedBlockSize: Int?
    private var expected = 0

    private var dmaActive = false
    private var dmaOut = false
    private var drainPending = false
    private var flushPending = false
    private var timeout = 0
    private var dmaControl: UInt8 = 0
    private var dmaStatus: UInt8 = 0

    private var countLatch: (low: UInt8, high: UInt8) = (0, 0)
    private var counter: UInt32 = 0
    private var fifo = FIFO()
    private var command = CommandPair()
    private var status = Status()
    private var phase: UInt8 = 0
    private var busID: UInt8 = 0
    private var cause: UInt8 = 0
    private var step: UInt8 = 0
    private var configuration: UInt8 = 0
    /// Selection timeout, sync period, sync offset, clock conversion, test.
    private var timing: [UInt8] = [0, 5, 0, 2, 0]
    /// Read-back of clock conversion, test and configuration 2.
    private var latched: [UInt8] = [0, 0, 0]

    // MARK: Lifecycle

    public init(is53C90A: Bool, targets: [Int: SCSITarget] = [:]) {
        self.is53C90A = is53C90A
        for (id, target) in targets where (0...6).contains(id) { slots[id] = target }
        var discarded: UInt32 = 0
        hardReset(&discarded)
    }

    public subscript(target id: Int) -> SCSITarget? {
        get { slots.indices.contains(id) ? slots[id] : nil }
        set {
            guard (0...6).contains(id) else { return }
            slots[id] = newValue
            if id == selected { selectedBlockSize = newValue?.blockSize }
        }
    }

    public mutating func reset(interrupts: inout UInt32) {
        resetTargets()
        hardReset(&interrupts)
    }

    private mutating func resetTargets() {
        for id in slots.indices { slots[id]?.reset() }
    }

    private mutating func softReset() {
        timeout = 0
        (dmaActive, dmaOut, drainPending, flushPending) = (false, false, false, false)
        expected = 0
        reply = nil
        offset = 0
        fifo = FIFO()
        status.remove(.terminalCount)
        counter = 0
        step = 0
        clearCommand()
    }

    private mutating func hardReset(_ interrupts: inout UInt32) {
        configuration &= 7
        fifo = FIFO()
        timing[1] = 5
        timing[2] = 0
        timing[3] = 2
        status.subtract([.interrupt, .errors])
        interrupts &= ~Self.interrupt
        cause = 0
        softReset()
        command.running = false
        command.queued = false
    }

    // MARK: Registers

    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        guard let reg = Self.register(address) else { throw BusError(address: address, write: false) }
        switch reg {
        case 0x00: return UInt8(truncatingIfNeeded: counter)
        case 0x01: return UInt8(truncatingIfNeeded: counter >> 8)
        case 0x02: return readFIFO(&interrupts)
        case 0x03: return command.current
        case 0x04: return status.rawValue & 0xF8 | phase & 7
        case 0x05:
            let value = cause
            if status.contains(.interrupt) {
                cause = 0
                status.subtract(.errors)
                try lower(&interrupts)
            }
            return value
        case 0x06: return step
        case 0x07: return UInt8(fifo.count)
        case 0x08: return configuration
        case 0x09, 0x0A: return latched[Int(reg) - 9]
        case 0x0B: return is53C90A ? latched[2] : 0
        case 0x20: return dmaControl
        case 0x21: return dmaStatus
        default: return 0x01
        }
    }

    private mutating func readFIFO(_ interrupts: inout UInt32) -> UInt8 {
        if let byte = fifo.pop() {
            if fifo.isEmpty, !dmaActive { drainPending = false }
            return byte
        }
        if dmaControl & Control.dmaMode == 0, let byte = transferByte() {
            dmaServiceComplete(filledBurst: false, interrupts: &interrupts)
            return byte
        }
        return 0
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        guard let reg = Self.register(address) else { throw BusError(address: address, write: true) }
        switch reg {
        case 0x00: countLatch.low = value
        case 0x01: countLatch.high = value
        case 0x02:
            if fifo.isFull {
                fifo.replaceLast(value)
                status.insert(.grossError)
            } else {
                fifo.append(value)
            }
        case 0x03: try writeCommand(value, &interrupts)
        case 0x04: busID = value
        case 0x05...0x07: timing[Int(reg) - 5] = value
        case 0x08: configuration = value
        case 0x09, 0x0A:
            latched[Int(reg) - 9] = value
            timing[Int(reg) - 6] = value
        case 0x0B: latched[2] = value
        case 0x20:
            dmaControl = value
            if value & Control.flush != 0 { flushPending = true }
            if value & Control.chipReset != 0 { hardReset(&interrupts) }
            if value & Control.interruptEnable == 0 {
                interrupts &= ~Self.interrupt
            } else if status.contains(.interrupt) {
                interrupts |= Self.interrupt
            }
        case 0x21: dmaStatus = value
        default: break
        }
    }

    // MARK: Command register

    private mutating func writeCommand(_ value: UInt8, _ interrupts: inout UInt32) throws {
        if !(command.resetPending && value & 0x7F != 0) {
            command.next = value
            if command.queued { status.insert(.grossError) }
        }
        switch command.next & 0x7F {
        case 0x02, 0x03:
            try start(command.next, &interrupts)
        default:
            if command.running {
                command.queued = true
            } else {
                command.current = command.next
                command.next = 0
                try start(command.current, &interrupts)
            }
        }
    }

    private mutating func clearCommand() {
        command.current = 0
        guard !command.resetPending else { return }
        command.next = 0
        command.queued = false
    }

    private mutating func finishCommand(_ interrupts: inout UInt32) throws {
        command.running = false
        guard command.queued else { return }
        command.current = command.next
        command.next = 0
        command.queued = false
        try start(command.current, &interrupts)
    }

    // MARK: Interrupt line

    private mutating func raise(_ interrupts: inout UInt32) {
        guard !status.contains(.interrupt) else { return }
        status.insert(.interrupt)
        if dmaControl & Control.interruptEnable != 0 { interrupts |= Self.interrupt }
    }

    private mutating func lower(_ interrupts: inout UInt32) throws {
        guard status.contains(.interrupt) else { return }
        status.remove(.interrupt)
        interrupts &= ~Self.interrupt
        try finishCommand(&interrupts)
    }

    private mutating func illegal(_ interrupts: inout UInt32) {
        clearCommand()
        cause |= Cause.illegal
        raise(&interrupts)
    }

    private mutating func report(_ value: UInt8, _ interrupts: inout UInt32) {
        cause = value
        raise(&interrupts)
    }

    // MARK: Commands

    private mutating func start(_ value: UInt8, _ interrupts: inout UInt32) throws {
        command.running = true
        let group = value & 0x70
        let allowedGroup: UInt8 = reply == nil ? 0x40 : 0x10
        if group != 0, group != allowedGroup { return illegal(&interrupts) }
        let dma = value & 0x80 != 0
        if dma {
            let latch = UInt32(countLatch.low) | UInt32(countLatch.high) << 8
            counter = latch == 0 ? 0x1_0000 : latch
            status.remove(.terminalCount)
        }

        switch value & 0x7F {
        case 0x00, 0x44:
            try finishCommand(&interrupts)
        case 0x01:
            fifo = FIFO()
            try finishCommand(&interrupts)
        case 0x02:
            hardReset(&interrupts)
        case 0x03:
            resetTargets()
            softReset()
            if configuration & 0x40 == 0 {
                phase = Phase.dataOut.rawValue
                report(Cause.busReset, &interrupts)
            } else {
                try finishCommand(&interrupts)
            }
        case 0x41, 0x42:
            try select(value, withATN: value & 0x7F == 0x42, &interrupts)
        case 0x10:
            try transferInformation(value, &interrupts)
        case 0x18:
            transferPad(&interrupts)
        case 0x11:
            if dma { throw Unsupported.command(value) }
            guard phase == Phase.status.rawValue, fifo.count <= 14, let reply else { return illegal(&interrupts) }
            fifo.append(reply.status)
            fifo.append(reply.message)
            phase = Phase.messageIn.rawValue
            report(Cause.functionComplete, &interrupts)
        case 0x12:
            guard phase == Phase.messageIn.rawValue else { return illegal(&interrupts) }
            reply = nil
            offset = 0
            expected = 0
            phase = Phase.dataOut.rawValue
            report(Cause.disconnect, &interrupts)
        case 0x40, 0x43, 0x45:
            throw Unsupported.command(value)
        default:
            illegal(&interrupts)
        }
    }

    private mutating func select(_ value: UInt8, withATN: Bool, _ interrupts: inout UInt32) throws {
        step = 0
        let id = Int(busID & 7)
        guard let target = slots[id], id != Int(configuration & 7) else {
            phase = Phase.status.rawValue
            cause = Cause.disconnect
            clearCommand()
            timeout = Int(timing[0]) * 8192 * Int(timing[3]) / 20
            if timeout == 0 { raise(&interrupts) }
            return
        }
        if value & 0x80 != 0 { throw Unsupported.command(value) }

        var cdb = fifo.bytes
        if withATN {
            let identify = cdb.isEmpty ? 0 : cdb.removeFirst()
            if identify & 0xB8 != 0x80 { throw Unsupported.identify(identify) }
            if cdb.count > 1 { cdb[1] = cdb[1] & 0x1F | (identify & 7) << 5 }
        }
        fifo = FIFO()
        selected = id
        var device = target
        let answer = device.execute(cdb)
        slots[id] = device
        selectedBlockSize = device.blockSize
        reply = answer
        offset = 0
        block = []
        expected = answer.dataOut
        phase = (expected > 0 ? Phase.dataOut : answer.data.isEmpty ? Phase.status : Phase.dataIn).rawValue
        step = 4
        cause = Cause.functionComplete | Cause.busService
        clearCommand()
        raise(&interrupts)
    }

    private var remainingIn: Int { reply == nil ? 0 : dataIn.count - offset }

    private mutating func nextDataByte() -> UInt8 {
        guard offset < dataIn.count else { return 0 }
        let byte = dataIn[offset]
        offset += 1
        if offset == dataIn.count { phase = Phase.status.rawValue }
        return byte
    }

    private mutating func transferInformation(_ value: UInt8, _ interrupts: inout UInt32) throws {
        let dma = value & 0x80 != 0
        if phase == Phase.dataOut.rawValue, reply != nil, expected > 0 {
            guard dma else { throw Unsupported.command(value) }
            dmaActive = true
            dmaOut = true
            return
        }
        guard phase == Phase.dataIn.rawValue, remainingIn > 0 else { return illegal(&interrupts) }
        if dma {
            dmaActive = true
            drainPending = true
            return
        }
        if fifo.isFull {
            status.insert(.grossError)
            return illegal(&interrupts)
        }
        fifo.append(nextDataByte())
        report(Cause.busService, &interrupts)
    }

    private mutating func transferPad(_ interrupts: inout UInt32) {
        let writing = phase == Phase.dataOut.rawValue && expected > 0
        guard reply != nil, phase == Phase.dataIn.rawValue || writing else { return illegal(&interrupts) }
        if writing {
            while phase == Phase.dataOut.rawValue, counter > 0 {
                counter -= 1
                deviceReceive(0)
            }
        } else {
            let skip = min(Int(counter), remainingIn)
            offset += skip
            counter -= UInt32(skip)
            if remainingIn == 0 { phase = Phase.status.rawValue }
        }
        if counter == 0 { status.insert(.terminalCount) } else { clearCommand() }
        report(Cause.busService, &interrupts)
    }

    // MARK: Timing

    public var selectionRemaining: Int { timeout }

    public mutating func advanceMicrosecond(interrupts: inout UInt32) {
        guard timeout > 0 else { return }
        timeout -= 1
        if timeout == 0 { raise(&interrupts) }
    }

    public mutating func pass(quietMicroseconds count: Int) {
        if timeout > 0 { timeout -= count }
    }

    // MARK: Board DMA

    public var dmaIdle: Bool { !dmaActive && !drainPending && !flushPending }
    public var dmaWrites: Bool { dmaActive && dmaOut }

    public mutating func takeDMAFlush() -> Bool {
        defer { flushPending = false }
        return flushPending
    }

    /// The next DATA IN byte from the device, counted when the device supplies it.
    private mutating func transferByte() -> UInt8? {
        guard dmaActive, counter > 0, phase == Phase.dataIn.rawValue, remainingIn > 0 else { return nil }
        counter -= 1
        return nextDataByte()
    }

    public mutating func dmaByte() -> UInt8? {
        guard dmaControl & Control.dmaMode != 0 else { return nil }
        if !fifo.isEmpty, drainPending {
            let byte = fifo.pop()
            if fifo.isEmpty, !dmaActive { drainPending = false }
            return byte
        }
        return transferByte()
    }

    /// One DATA OUT byte reaching the device, gathered into whole blocks.
    private mutating func deviceReceive(_ byte: UInt8) {
        block.append(byte)
        expected -= 1
        // The target is written in place, not copied out for every byte.
        guard let blockSize = selectedBlockSize else {
            reply?.status = 2
            expected = 0
            phase = Phase.status.rawValue
            return
        }
        guard block.count == blockSize else { return }
        if slots[selected]?.write(block) != true {
            reply?.status = 2
            expected = 0
        }
        block.removeAll(keepingCapacity: true)
        if expected == 0 { phase = Phase.status.rawValue }
    }

    public mutating func dmaWritePrologue() -> Bool {
        while counter > 0, phase == Phase.dataOut.rawValue, let byte = fifo.pop() {
            counter -= 1
            deviceReceive(byte)
        }
        return dmaControl & Control.dmaMode != 0
    }

    public mutating func dmaAccept(_ byte: UInt8) -> Bool {
        guard dmaWrites, counter > 0, phase == Phase.dataOut.rawValue else { return false }
        counter -= 1
        deviceReceive(byte)
        return true
    }

    public mutating func dmaServiceComplete(filledBurst: Bool, interrupts: inout UInt32) {
        if dmaControl & Control.dmaMode == 0 {
            while !fifo.isFull, let byte = transferByte() { fifo.append(byte) }
        }
        if filledBurst {
            let top: UInt8 = dmaStatus & 0xC0 == 0x40 ? 0xC0 : 0x40
            dmaStatus = dmaStatus & 0x3F | top
        }
        let workingPhase = dmaOut ? Phase.dataOut.rawValue : Phase.dataIn.rawValue
        guard dmaActive, counter == 0 || phase != workingPhase else { return }
        dmaActive = false
        dmaOut = false
        if fifo.isEmpty { drainPending = false }
        if counter == 0 { status.insert(.terminalCount) } else { clearCommand() }
        report(Cause.busService, &interrupts)
    }
}
