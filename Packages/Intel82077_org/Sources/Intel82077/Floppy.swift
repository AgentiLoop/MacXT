// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import EmulatorMedia

/// Board-supplied DMA transfer boundary; implementations own channel state and RAM mapping.
public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}

import Foundation

/// Intel 82077 command/register interface with one image-backed drive.
/// FORMAT's fill byte and supplied C/H/R/N IDs follow Intel 290410-001 §6.1.7.
/// NeXT board wiring, event delays and read/write end-of-cylinder results remain
/// compatibility policy; this is not a cycle-accurate or complete chip model.
public struct Floppy {
    public init() {}
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8), pretrack(UInt8)
        public var description: String {
            switch self {
            case .command(let value): String(format: "Unimplemented floppy command $%02X", value)
            case .pretrack(let value): "Unimplemented floppy write precompensation track \(value)"
            }
        }
    }
    public enum ImageError: Error, CustomStringConvertible {
        case size(Int)
        public var description: String {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            switch self {
            case .size(let count):
                return "A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not \(formatter.string(from: count as NSNumber) ?? String(count))"
            }
        }
    }

    public static let interrupt: UInt32 = 0x80
    public static let sizes = [737_280, 1_474_560, 2_949_120]
    private var media: Media?
    public var hasMedia: Bool { media != nil }
    public private(set) var hasDMA = false
    public private(set) var deadline: UInt64?
    private var dor: UInt8 = 0, rate: UInt8 = 0, msr: UInt8 = 0
    private var irq = false, motor = false, impliedSeek = false
    private var cylinder: UInt8 = 0, head: UInt8 = 0, sector: UInt8 = 0
    private var presentCylinder: UInt8 = 0
    private var st0: UInt8 = 0, st1: UInt8 = 0, st2: UInt8 = 0
    private var command: UInt8?
    private var parameters: [UInt8] = [], results: [UInt8] = []
    private enum Operation { case read, write, format }
    private struct Transfer {
        public let operation: Operation
        public var remaining: Int
        public let fill: UInt8
        public var bytes: [UInt8] = []
        public var position = 0
        public var length: Int { operation == .format ? 4 : 512 }
    }
    private enum Work { case idle, poll, interrupt, transfer(Transfer) }
    private var work = Work.idle
    private var selected: Bool { dor & 3 == 0 }
    private var sectorsPerTrack: Int { (media?.byteCount ?? 0) / (80 * 2 * 512) }
    private var sectorTime: UInt64 {
        switch media?.byteCount {
        case 737_280: 22_000
        case 1_474_560: 11_000
        case 2_949_120: 5_500
        default: 1_000
        }
    }

    public mutating func insert(_ disk: Media) throws {
        guard Self.sizes.contains(disk.byteCount) else { throw ImageError.size(disk.byteCount) }
        media = disk
        motor = false
        cylinder = 0; head = 0; sector = 0
    }
    public mutating func eject() { media = nil; motor = false }

    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0: return (irq ? 0x80 : 0) | (selected && media?.isWritable == false ? 0 : 2)
        case 1: return 0xC0
        case 2: return dor & 15 | (motor ? 0x10 : 0)
        case 4: return msr
        case 5:
            let byte = results.isEmpty ? 0 : results.removeFirst()
            if results.isEmpty {
                msr = msr & ~0x40 | 0x80
                acknowledge(&interrupts)
            }
            return byte
        case 8:
            guard selected else { return 4 }
            switch media?.byteCount {
            case 737_280: return 3
            case 1_474_560: return 2
            case 2_949_120: return 1
            default: return 0
            }
        default: return 0
        }
    }

    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let changed = dor ^ value
            dor = value
            if changed & 4 != 0 {
                cancel(&interrupts)
                if value & 4 != 0 { start(now) }
            }
            if changed & 0xF0 != 0 && selected { motor = value & 0x10 != 0 }
        case 4:
            if value & 0x80 != 0 { cancel(&interrupts); start(now) }
        case 5: try collect(value, now: now, interrupts: &interrupts)
        case 7: rate = value & 3
        case 8:
            hasDMA = value & 0x40 != 0
            if value & 0x20 != 0 { reset(interrupts: &interrupts) }
            if value & 0x80 != 0 && selected { eject() }
        default: break
        }
    }

    private mutating func acknowledge(_ interrupts: inout UInt32) {
        irq = false
        interrupts &= ~Self.interrupt
    }
    private mutating func cancel(_ interrupts: inout UInt32) {
        acknowledge(&interrupts)
        command = nil
        parameters.removeAll(keepingCapacity: true)
        results.removeAll(keepingCapacity: true)
        work = .idle
        deadline = nil
        msr &= ~0x4F
        st0 = 0; st1 = 0; st2 = 0
    }
    private mutating func start(_ now: UInt64) {
        msr = 0x80
        work = .poll
        deadline = now + 1_000_000
    }
    public mutating func reset(interrupts: inout UInt32) {
        cancel(&interrupts)
        dor = 0
        motor = false
        presentCylinder = 0
    }
    private mutating func interrupt(_ interrupts: inout UInt32) {
        work = .idle
        deadline = nil
        irq = true
        msr = results.isEmpty ? 0x80 : 0xC0
        interrupts |= Self.interrupt
    }
    private mutating func transferResult() {
        results = [st0 | head << 2, st1, st2, cylinder, head, sector, media == nil ? 0 : 2]
    }
    private mutating func fail(_ status1: UInt8, status2: UInt8 = 0) {
        st0 |= 0x40
        st1 |= status1
        st2 |= status2
    }
    private mutating func reply(at time: UInt64) {
        transferResult()
        work = .interrupt
        deadline = time
    }

    private mutating func collect(_ byte: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        msr |= 0x80
        if command == nil { command = byte; parameters.removeAll(keepingCapacity: true) }
        else { parameters.append(byte) }
        guard let opcode = command else { return }
        let count: Int = switch opcode & 31 {
        case 3, 15: 2
        case 4, 7, 10, 18: 1
        case 19: 3
        case 13: 5
        case 2, 5, 6, 9, 12, 17, 22, 25, 29: 8
        default: 0
        }
        guard parameters.count == count else { return }
        command = nil
        try execute(opcode, now: now, interrupts: &interrupts)
    }

    private mutating func execute(_ opcode: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        switch opcode & 31 {
        case 5, 6, 13:
            begin(opcode & 31 == 13 ? .format : opcode & 31 == 6 ? .read : .write, now: now)
        case 10:
            guard drivePresent(now) else { return }
            head = parameters[0] >> 2 & 1
            st0 = 0; st1 = 0; st2 = 0
            validateMedia(writing: false)
            reply(at: now + sectorTime)
        case 7, 15:
            if opcode & 31 == 15 && opcode & 0x80 != 0 { throw Unsupported.command(opcode) }
            if opcode & 31 == 7 && parameters[0] & 3 != 0 { return }
            let target: UInt8 = opcode & 31 == 7 ? 0 : parameters[1]
            var delay: UInt64 = 0
            st0 = 0x20; st1 = 0; st2 = 0
            if parameters[0] & 3 == 0 {
                if opcode & 31 == 7 { msr |= 1 } else { head = parameters[0] >> 2 & 1 }
                delay = seek(target)
            }
            presentCylinder = target
            work = .interrupt
            deadline = now + delay
        case 8:
            acknowledge(&interrupts)
            results = [st0, presentCylinder]
            msr |= 0xC0
        case 3, 18: break
        case 19:
            guard parameters[2] == 0 else { throw Unsupported.pretrack(parameters[2]) }
            impliedSeek = parameters[1] & 0x40 != 0
            if parameters[1] & 0x10 != 0, case .poll = work { work = .idle; deadline = nil }
        case 2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29:
            throw Unsupported.command(opcode)
        default:
            st0 = 0x80
            results = [0x80]
            work = .interrupt
            deadline = now + 1_000
        }
    }

    private mutating func drivePresent(_ now: UInt64) -> Bool {
        let drive = parameters[0] & 3
        guard drive != 0 else { return true }
        let side = parameters[0] >> 2 & 1
        st0 = 0x40 | side << 2 | drive; st1 = 4; st2 = 0
        results = [st0, st1, st2, 0, side, 0, 0]
        work = .interrupt
        deadline = now + 1_000
        return false
    }
    private mutating func seek(_ target: UInt8) -> UInt64 {
        let distance = abs(Int(target) - Int(cylinder))
        cylinder = target
        st0 |= 0x20
        return UInt64(min(distance, 80) * 2_500)
    }
    private mutating func validateMedia(writing: Bool) {
        let required: UInt8? = switch media?.byteCount {
        case 737_280: 2
        case 1_474_560: 0
        case 2_949_120: 3
        default: nil
        }
        if required != rate { fail(4) }
        if writing && media?.isWritable != true { fail(2) }
    }
    private mutating func begin(_ operation: Operation, now: UInt64) {
        guard drivePresent(now) else { return }
        st0 = 0; st1 = 0; st2 = 0
        head = parameters[0] >> 2 & 1
        var delay: UInt64 = 0
        let count: Int
        let fill: UInt8
        if operation == .format {
            sector = 1
            count = Int(parameters[2])
            fill = parameters[4]
            if parameters[1] != 2 || count == 0 || count > sectorsPerTrack { fail(4) }
        } else {
            if impliedSeek { delay = seek(parameters[1]) }
            sector = parameters[3]
            count = Int(parameters[5]) - Int(sector) + 1
            fill = 0
            if cylinder != parameters[1] || head != parameters[2] { fail(0, status2: 0x10) }
            if parameters[4] != 2 || sector == 0 || count <= 0 { fail(4) }
        }
        validateMedia(writing: operation != .read)
        if st0 & 0x40 != 0 {
            reply(at: operation == .format ? now : now + delay + sectorTime)
        } else {
            work = .transfer(Transfer(operation: operation, remaining: count, fill: fill))
            deadline = now + delay + sectorTime
        }
    }
    private mutating func offset() -> Int? {
        if Int(sector) > sectorsPerTrack { fail(0x80) }
        if sector == 0 || cylinder >= 80 || media == nil { fail(4) }
        guard st0 & 0x40 == 0 else { return nil }
        return ((Int(cylinder) * 2 + Int(head)) * sectorsPerTrack + Int(sector) - 1) * 512
    }
    private mutating func completedSector(_ transfer: inout Transfer) {
        sector += 1
        transfer.remaining -= 1
        if transfer.remaining == 0 && transfer.operation != .format {
            // Retained guest-visible completion convention, not a hardware claim.
            st0 = 0x40
            st1 |= 0x80
        }
    }

    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        deadline = nil
        guard case .transfer(var transfer) = work else {
            if case .idle = work { return }
            interrupt(&interrupts)
            return
        }
        if transfer.operation == .read {
            if transfer.bytes.isEmpty {
                guard let start = offset() else { transferResult(); interrupt(&interrupts); return }
                guard let data = media?.read(start..<start + 512) else {
                    fail(4); transferResult(); interrupt(&interrupts); return
                }
                transfer.bytes = Array(data)
                transfer.position = 0
                completedSector(&transfer)
            }
            let before = transfer.position
            if hasDMA {
                try dma.floppyToMemory(nextByte: {
                    guard transfer.position < transfer.bytes.count else { return nil }
                    defer { transfer.position += 1 }
                    return transfer.bytes[transfer.position]
                }, ram: &ram, interrupts: &interrupts)
            }
            if transfer.position == before { fail(0x10); transferResult(); interrupt(&interrupts); return }
            if transfer.position == transfer.bytes.count { transfer.bytes.removeAll(keepingCapacity: true) }
        } else if transfer.bytes.count < transfer.length {
            let before = transfer.bytes.count
            if hasDMA {
                try dma.floppyFromMemory(accept: {
                    guard transfer.bytes.count < transfer.length else { return false }
                    transfer.bytes.append($0)
                    return true
                }, ram: ram, interrupts: &interrupts)
            }
            if transfer.bytes.count == before { fail(0x10); transferResult(); interrupt(&interrupts); return }
        } else {
            if transfer.operation == .format {
                let id = transfer.bytes
                sector = id[2]
                if id[0] != cylinder || id[1] != head || id[3] != 2 { fail(4) }
            }
            guard let start = offset() else { transferResult(); interrupt(&interrupts); return }
            let bytes = transfer.operation == .format ? [UInt8](repeating: transfer.fill, count: 512) : transfer.bytes
            guard media?.write(bytes, at: start) == true else {
                fail(media?.isWritable == false ? 2 : 4); transferResult(); interrupt(&interrupts); return
            }
            completedSector(&transfer)
            transfer.bytes.removeAll(keepingCapacity: true)
        }
        if transfer.remaining == 0 && transfer.bytes.isEmpty {
            transferResult()
            interrupt(&interrupts)
        } else {
            work = .transfer(transfer)
            deadline = now + sectorTime
        }
    }
}
