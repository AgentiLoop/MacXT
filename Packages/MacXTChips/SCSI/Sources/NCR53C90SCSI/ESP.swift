// Manual: NCR 53C90/53C90A Enhanced SCSI Processor (ESP) data manual (not held by the project; see
//   CLEANROOM_SPEC.md): transfer counter (0-1), FIFO (2), command (3), status/destination ID (4),
//   interrupt/timeout (5), sequence step (6), FIFO flags (7), configuration (8), clock conversion
//   (9), configuration 2 on the 53C90A (11). The address $02014000, the DMA CSR $02000010
//   and the interrupt bit: NetBSD sys/arch/next68k/include/cpu.h (NEXT_P_SCSI).

import Foundation
import SCSITargetKit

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
            case let .command(value): return "Unimplemented ESP command $" + String(value, radix: 16, uppercase: true)
            case let .identify(value): return "Unimplemented ESP message $" + String(value, radix: 16, uppercase: true)
            }
        }
    }
    public static let interrupt: UInt32 = 0x0000_1000
    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x02014000...0x02015FFF).contains(address) else { return nil }
        let value = address & 0x12F
        return value < 16 || value == 0x20 || value == 0x21 ? value : nil
    }

    private let revisionA: Bool
    private var devices: [Int: SCSITarget]
    private var configuration: UInt8 = 0
    private var readbacks = [UInt8](repeating: 0, count: 3)
    private var destination: UInt8 = 0
    private var timeout: UInt8 = 0
    private var conversion = 2
    private var countLatch = 0
    private var counter = 0
    private var phase: UInt8 = 0
    private var pending = false
    private var grossError = false
    private var terminal = false
    private var cause: UInt8 = 0
    private var step: UInt8 = 0
    private var command: UInt8 = 0
    private var busy = false
    private var waiting: UInt8?
    private var stickyReset = false
    private var fifo: [UInt8] = []
    private var control: UInt8 = 0
    private var dmaStatus: UInt8 = 0
    private var flush = false
    private var draining = false
    private enum Transfer { case input, output }
    private var transfer: Transfer?
    private var selected: Int?
    private var reply: SCSITarget.Reply?
    private var position = 0
    private var expected = 0
    private var block: [UInt8] = []
    public private(set) var selectionRemaining = 0

    public init(is53C90A: Bool, targets: [Int: SCSITarget] = [:]) {
        revisionA = is53C90A
        devices = targets.filter { (0...6).contains($0.key) }
    }
    public subscript(target id: Int) -> SCSITarget? {
        get { (0...6).contains(id) ? devices[id] : nil }
        set { if (0...6).contains(id) { devices[id] = newValue } }
    }

    private mutating func clearCommand() {
        command = 0
        waiting = nil
    }
    private mutating func busReset() {
        selectionRemaining = 0
        transfer = nil
        draining = false
        flush = false
        selected = nil
        reply = nil
        position = 0
        expected = 0
        block.removeAll(keepingCapacity: true)
        fifo.removeAll(keepingCapacity: true)
        terminal = false
        counter = 0
        step = 0
        clearCommand()
    }
    private mutating func chipReset(_ interrupts: inout UInt32) {
        configuration &= 7
        conversion = 2
        pending = false
        grossError = false
        cause = 0
        interrupts &= ~Self.interrupt
        busReset()
        busy = false
        waiting = nil
    }
    public mutating func reset(interrupts: inout UInt32) {
        for id in devices.keys { devices[id]?.reset() }
        chipReset(&interrupts)
    }
    private mutating func raise(_ interrupts: inout UInt32) {
        guard !pending else { return }
        pending = true
        if control & 0x20 != 0 { interrupts |= Self.interrupt }
    }
    private mutating func finish(_ interrupts: inout UInt32) throws {
        busy = false
        if let next = waiting {
            waiting = nil
            try start(next, &interrupts)
        }
    }
    private mutating func illegal(_ interrupts: inout UInt32) {
        clearCommand()
        cause |= 0x40
        raise(&interrupts)
    }

    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        guard let register = Self.register(address) else { throw BusError(address: address, write: false) }
        switch register {
        case 0: return UInt8(truncatingIfNeeded: counter)
        case 1: return UInt8(truncatingIfNeeded: counter >> 8)
        case 2:
            if !fifo.isEmpty { return popFIFO() }
            if control & 0x10 == 0, let byte = deviceByte() {
                dmaServiceComplete(filledBurst: false, interrupts: &interrupts)
                return byte
            }
            return 0
        case 3: return command
        case 4: return phase | (pending ? 0x80 : 0) | (grossError ? 0x40 : 0) | (terminal ? 0x10 : 0)
        case 5:
            let result = cause
            if pending {
                cause = 0
                pending = false
                grossError = false
                interrupts &= ~Self.interrupt
                try finish(&interrupts)
            }
            return result
        case 6: return step
        case 7: return UInt8(fifo.count)
        case 8: return configuration
        case 9, 10: return readbacks[Int(register) - 9]
        case 11: return revisionA ? readbacks[2] : 0
        case 0x20: return control
        case 0x21: return dmaStatus
        default: return 1
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        guard let register = Self.register(address) else { throw BusError(address: address, write: true) }
        switch register {
        case 0: countLatch = (countLatch & 0xFF00) | Int(value)
        case 1: countLatch = (countLatch & 255) | (Int(value) << 8)
        case 2:
            if fifo.count == 16 { fifo[15] = value; grossError = true }
            else { fifo.append(value) }
        case 3:
            let opcode = value & 0x7F
            if stickyReset && opcode != 0 { chipReset(&interrupts); return }
            if opcode == 0 { stickyReset = false }
            if opcode == 2 {
                stickyReset = true
                chipReset(&interrupts)
            } else if opcode == 3 {
                for id in devices.keys { devices[id]?.reset() }
                busReset()
                if configuration & 0x40 == 0 {
                    busy = true
                    phase = 0
                    cause = 0x80
                    raise(&interrupts)
                } else { try finish(&interrupts) }
            } else if busy {
                if waiting != nil { grossError = true }
                waiting = value
            } else { try start(value, &interrupts) }
        case 4: destination = value
        case 5: timeout = value
        case 8: configuration = value
        case 9: readbacks[0] = value; conversion = Int(value)
        case 10, 11: readbacks[Int(register) - 9] = value
        case 0x20:
            control = value
            if value & 4 != 0 { flush = true }
            if value & 2 != 0 { chipReset(&interrupts) }
            if value & 0x20 == 0 { interrupts &= ~Self.interrupt }
            else if pending { interrupts |= Self.interrupt }
        case 0x21: dmaStatus = value
        default: break
        }
    }

    private mutating func start(_ value: UInt8, _ interrupts: inout UInt32) throws {
        busy = true
        command = value
        let group = value & 0x70
        guard group == 0 || group == (selected == nil ? 0x40 : 0x10) else {
            illegal(&interrupts)
            return
        }
        let dma = value & 0x80 != 0
        if dma { counter = countLatch == 0 ? 65536 : countLatch; terminal = false }
        switch value & 0x7F {
        case 0, 0x44: try finish(&interrupts)
        case 1:
            fifo.removeAll(keepingCapacity: true)
            try finish(&interrupts)
        case 0x40, 0x43, 0x45: throw Unsupported.command(value)
        case 0x41, 0x42:
            step = 0
            let id = Int(destination & 7)
            guard var target = devices[id], id != Int(configuration & 7) else {
                phase = 3
                cause = 0x20
                clearCommand()
                selectionRemaining = Int(timeout) * 8192 * conversion / 20
                if selectionRemaining == 0 { raise(&interrupts) }
                return
            }
            if dma { throw Unsupported.command(value) }
            var cdb = fifo
            if value & 0x7F == 0x42 {
                let identify = cdb.first ?? 0
                guard identify & 0x80 != 0 && identify & 0x38 == 0 else { throw Unsupported.identify(identify) }
                cdb.removeFirst()
                if cdb.count > 1 { cdb[1] = (cdb[1] & 0x1F) | ((identify & 7) << 5) }
            }
            fifo.removeAll(keepingCapacity: true)
            reply = target.execute(cdb)
            devices[id] = target
            selected = id
            position = 0
            expected = reply!.dataOut
            block.removeAll(keepingCapacity: true)
            phase = expected != 0 ? 0 : (reply!.data.isEmpty ? 3 : 1)
            step = 4
            cause = 0x18
            clearCommand()
            raise(&interrupts)
        case 0x10:
            if selected != nil && phase == 0 && expected > 0 {
                guard dma else { throw Unsupported.command(value) }
                transfer = .output
            } else if phase == 1 && position < (reply?.data.count ?? 0) {
                if dma { transfer = .input; draining = true }
                else if fifo.count == 16 { grossError = true; illegal(&interrupts) }
                else {
                    fifo.append(reply!.data[position])
                    position += 1
                    if position == reply!.data.count { phase = 3 }
                    cause = 0x10
                    raise(&interrupts)
                }
            } else { illegal(&interrupts) }
        case 0x18:
            guard selected != nil && (phase == 1 || (phase == 0 && expected > 0)) else {
                illegal(&interrupts)
                return
            }
            if phase == 0 {
                while phase == 0 && counter > 0 { counter -= 1; deviceInput(0) }
            } else {
                let amount = min(counter, reply!.data.count - position)
                counter -= amount
                position += amount
                if position == reply!.data.count { phase = 3 }
            }
            if counter == 0 { terminal = true } else { clearCommand() }
            cause = 0x10
            raise(&interrupts)
        case 0x11:
            if dma { throw Unsupported.command(value) }
            guard phase == 3 && fifo.count <= 14 else { illegal(&interrupts); return }
            fifo.append(reply?.status ?? 0)
            fifo.append(0)
            phase = 7
            cause = 8
            raise(&interrupts)
        case 0x12:
            guard phase == 7 else { illegal(&interrupts); return }
            selected = nil
            reply = nil
            expected = 0
            phase = 0
            cause = 0x20
            raise(&interrupts)
        default: illegal(&interrupts)
        }
    }

    private mutating func popFIFO() -> UInt8 {
        let byte = fifo.removeFirst()
        if fifo.isEmpty && transfer == nil { draining = false }
        return byte
    }
    private mutating func deviceByte() -> UInt8? {
        guard transfer != nil, counter > 0, phase == 1, let reply, position < reply.data.count else { return nil }
        let byte = reply.data[position]
        position += 1
        counter -= 1
        if position == reply.data.count { phase = 3 }
        return byte
    }
    private mutating func deviceInput(_ byte: UInt8) {
        guard let id = selected, var target = devices[id] else {
            reply?.status = 2
            expected = 0
            phase = 3
            return
        }
        block.append(byte)
        expected -= 1
        if block.count == target.blockSize {
            if !target.write(block) { reply?.status = 2; expected = 0 }
            devices[id] = target
            block.removeAll(keepingCapacity: true)
        }
        if expected == 0 { phase = 3 }
    }
    public var dmaIdle: Bool { transfer == nil && !draining && !flush }
    public var dmaWrites: Bool { transfer == .output }
    public mutating func takeDMAFlush() -> Bool {
        let result = flush
        flush = false
        return result
    }
    public mutating func dmaByte() -> UInt8? {
        guard control & 0x10 != 0 else { return nil }
        if draining && !fifo.isEmpty { return popFIFO() }
        return deviceByte()
    }
    public mutating func dmaWritePrologue() -> Bool {
        while !fifo.isEmpty && counter > 0 && phase == 0 {
            counter -= 1
            deviceInput(popFIFO())
        }
        return control & 0x10 != 0
    }
    public mutating func dmaAccept(_ byte: UInt8) -> Bool {
        guard transfer == .output, counter > 0, phase == 0 else { return false }
        counter -= 1
        deviceInput(byte)
        return true
    }
    public mutating func dmaServiceComplete(filledBurst: Bool, interrupts: inout UInt32) {
        if control & 0x10 == 0 {
            while fifo.count < 16, let byte = deviceByte() { fifo.append(byte) }
        }
        if filledBurst { dmaStatus = (dmaStatus & 0x3F) | (dmaStatus & 0xC0 == 0x40 ? 0xC0 : 0x40) }
        if let active = transfer, counter == 0 || phase != (active == .output ? 0 : 1) {
            transfer = nil
            if fifo.isEmpty { draining = false }
            if counter == 0 { terminal = true } else { clearCommand() }
            cause = 0x10
            raise(&interrupts)
        }
    }
    public mutating func advanceMicrosecond(interrupts: inout UInt32) {
        if selectionRemaining > 0 {
            selectionRemaining -= 1
            if selectionRemaining == 0 { raise(&interrupts) }
        }
    }
    public mutating func pass(quietMicroseconds count: Int) {
        if selectionRemaining > 0 { selectionRemaining -= count }
    }
}
