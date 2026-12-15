import EmulatorMedia
import Foundation

/// The board's DMA channel as the floppy controller sees it.
public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}

/// Intel 82077 floppy controller with one image-backed 3.5" drive (drive 0), plus the NeXT
/// board's floppy control byte.
public struct Floppy {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case pretrack(UInt8)

        public var description: String {
            switch self {
            case let .command(op): "Unimplemented floppy command $" + Hex.byte(op)
            case let .pretrack(track): "Unimplemented floppy write precompensation track \(track)"
            }
        }
    }

    public enum ImageError: Error, CustomStringConvertible {
        case size(Int)

        public var description: String {
            "A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not \(Self.grouped(size))"
        }

        private var size: Int { if case let .size(n) = self { n } else { 0 } }

        private static func grouped(_ n: Int) -> String {
            var digits = Array(String(n.magnitude))
            var i = digits.count - 3
            while i > 0 { digits.insert(",", at: i); i -= 3 }
            return (n < 0 ? "-" : "") + String(digits)
        }
    }

    public static let interrupt: UInt32 = 0x80
    public static let sizes = [737_280, 1_474_560, 2_949_120]

    public var hasMedia: Bool { disk != nil }
    public private(set) var hasDMA = false
    public private(set) var deadline: UInt64?

    // MARK: State

    private enum Operation { case read, write, format }

    private struct Transfer {
        var operation: Operation
        var remaining: Int
        var fill: UInt8
        var buffer: [UInt8] = []
        var position = 0
        var unit: Int { operation == .format ? 4 : 512 }
    }

    private enum Work {
        case idle, poll, interrupt
        case transfer(Transfer)
    }

    /// The three status registers; `fail` marks an abnormal termination.
    private struct Status {
        var st0: UInt8 = 0, st1: UInt8 = 0, st2: UInt8 = 0
        var failed: Bool { st0 & 0x40 != 0 }
        mutating func fail(_ s1: UInt8, _ s2: UInt8 = 0) {
            st0 |= 0x40; st1 |= s1; st2 |= s2
        }
    }

    /// What the inserted image implies about the medium.
    private struct Geometry {
        let sectorsPerTrack: Int
        let sectorTime: UInt64
        let dataRate: UInt8?
        let mediaID: UInt8

        /// A 3.5" disk turns 300 times a minute.
        static let revolution: UInt64 = 60_000_000 / 300

        init(bytes: Int?) {
            let table: [Int: (UInt8, UInt8)] = [737_280: (2, 3), 1_474_560: (0, 2), 2_949_120: (3, 1)]
            let row = bytes.flatMap { table[$0] }
            sectorsPerTrack = (bytes ?? 0) / (80 * 2 * 512)
            // A sector passes the head in its share of a turn; with no disk nothing turns.
            sectorTime = sectorsPerTrack > 0 ? Self.revolution / UInt64(sectorsPerTrack) : 1_000
            dataRate = row?.0
            mediaID = row?.1 ?? 0
        }
    }

    private var disk: Media?
    private var dor: UInt8 = 0
    private var rate: UInt8 = 0
    private var msr: UInt8 = 0
    private var irq = false
    private var motor = false
    private var impliedSeek = false
    private var stepRate: UInt8 = 0
    private var cylinder = 0
    private var head = 0
    private var sector = 0
    private var presentCylinder = 0
    private var status = Status()
    private var opcode: UInt8?
    private var params = SIMD8<UInt8>(repeating: 0)
    private var parameterCount = 0
    private var parametersRemaining = 0
    private var results: [UInt8] = []
    private var work = Work.idle

    /// Worked out once per insert or eject, not on every sector.
    private var geometry = Geometry(bytes: nil)
    private var driveZeroSelected: Bool { dor & 3 == 0 }

    public init() {}

    // MARK: Media

    public mutating func insert(_ disk: Media) throws {
        guard Self.sizes.contains(disk.byteCount) else { throw ImageError.size(disk.byteCount) }
        self.disk = disk
        geometry = Geometry(bytes: disk.byteCount)
        motor = false
        (cylinder, head, sector) = (0, 0, 0)
    }

    public mutating func eject() {
        disk = nil
        geometry = Geometry(bytes: nil)
        motor = false
    }

    // MARK: Registers

    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0:
            let protected = driveZeroSelected && disk.map { !$0.isWritable } == true
            return (irq ? 0x80 : 0) | (protected ? 0x00 : 0x02)
        case 1: return 0xC0
        case 2: return dor & 0x0F | (motor ? 0x10 : 0)
        case 4: return msr
        case 5: return popResult(interrupts: &interrupts)
        case 8: return driveZeroSelected ? geometry.mediaID : 4
        default: return 0
        }
    }

    private mutating func popResult(interrupts: inout UInt32) -> UInt8 {
        let value = results.isEmpty ? 0 : results.removeFirst()
        if results.isEmpty {
            msr = msr & ~0x40 | 0x80
            acknowledge(&interrupts)
        }
        return value
    }

    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let flipped = dor ^ value
            dor = value
            if flipped & 0x04 != 0 {
                cancel(&interrupts)
                if value & 0x04 != 0 { startPolling(now) }
            }
            if flipped & 0xF0 != 0, driveZeroSelected { motor = value & 0x10 != 0 }
        case 4:
            if value & 0x80 != 0 {
                cancel(&interrupts)
                startPolling(now)
            }
        case 5:
            try collect(value, now: now, interrupts: &interrupts)
        case 7:
            rate = value & 3
        case 8:
            hasDMA = value & 0x40 != 0
            if value & 0x20 != 0 { reset(interrupts: &interrupts) }
            if value & 0x80 != 0, driveZeroSelected { eject() }
        default:
            break
        }
    }

    // MARK: Reset and interrupts

    public mutating func reset(interrupts: inout UInt32) {
        cancel(&interrupts)
        dor = 0
        motor = false
        presentCylinder = 0
    }

    private mutating func acknowledge(_ interrupts: inout UInt32) {
        irq = false
        interrupts &= ~Self.interrupt
    }

    private mutating func cancel(_ interrupts: inout UInt32) {
        acknowledge(&interrupts)
        opcode = nil
        parameterCount = 0
        parametersRemaining = 0
        results = []
        work = .idle
        deadline = nil
        msr &= ~0x4F
        status = Status()
    }

    private mutating func startPolling(_ now: UInt64) {
        msr = 0x80
        work = .poll
        deadline = now + 1_000_000
    }

    private mutating func raise(_ interrupts: inout UInt32) {
        work = .idle
        deadline = nil
        irq = true
        msr = results.isEmpty ? 0x80 : 0xC0
        interrupts |= Self.interrupt
    }

    private mutating func postResult() {
        results = [status.st0 | UInt8(head << 2), status.st1, status.st2,
                   UInt8(truncatingIfNeeded: cylinder), UInt8(head), UInt8(truncatingIfNeeded: sector),
                   hasMedia ? 2 : 0]
    }

    private mutating func reply(at time: UInt64) {
        postResult()
        schedule(.interrupt, at: time)
    }

    private mutating func schedule(_ next: Work, at time: UInt64) {
        work = next
        deadline = time
    }

    // MARK: Commands

    private static let parameterCounts: [Int: Int] = {
        var table: [Int: Int] = [:]
        for (count, ops) in [(1, [4, 7, 10, 18]), (2, [3, 15]), (3, [19]), (5, [13]),
                             (8, [2, 5, 6, 9, 12, 17, 22, 25, 29])] {
            for op in ops { table[op] = count }
        }
        return table
    }()

    private mutating func collect(_ byte: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        msr |= 0x80
        let command: UInt8
        if let pending = opcode {
            command = pending
            params[parameterCount] = byte
            parameterCount += 1
            parametersRemaining -= 1
        } else {
            command = byte
            opcode = byte
            parameterCount = 0
            parametersRemaining = Self.parameterCounts[Int(command & 0x1F), default: 0]
        }
        guard parametersRemaining == 0 else { return }
        opcode = nil
        try execute(command, now: now, interrupts: &interrupts)
    }

    private mutating func execute(_ op: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        switch op & 0x1F {
        case 5: beginTransfer(.write, now: now)
        case 6: beginTransfer(.read, now: now)
        case 13: beginTransfer(.format, now: now)
        case 10:
            guard driveCheck(now: now) else { return }
            head = Int(params[0] >> 2 & 1)
            status = Status()
            validateMedia(writing: false)
            reply(at: now + geometry.sectorTime)
        case 7, 15:
            try moveHeads(op, now: now)
        case 8:
            acknowledge(&interrupts)
            results = [status.st0, UInt8(truncatingIfNeeded: presentCylinder)]
            msr |= 0xC0
        case 3:
            stepRate = params[0] >> 4
        case 18:
            break
        case 19:
            if params[2] != 0 { throw Unsupported.pretrack(params[2]) }
            impliedSeek = params[1] & 0x40 != 0
            if params[1] & 0x10 != 0, case .poll = work {
                work = .idle
                deadline = nil
            }
        case 2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29:
            throw Unsupported.command(op)
        default:
            status.st0 = 0x80
            results = [0x80]
            schedule(.interrupt, at: now + 1_000)
        }
    }

    private mutating func moveHeads(_ op: UInt8, now: UInt64) throws {
        let recalibrate = op & 0x1F == 7
        if !recalibrate, op & 0x80 != 0 { throw Unsupported.command(op) }
        let driveZero = params[0] & 3 == 0
        if recalibrate, !driveZero { return }
        let target = recalibrate ? 0 : Int(params[1])
        status = Status(st0: 0x20)
        var delay: UInt64 = 0
        if driveZero {
            if recalibrate { msr |= 0x01 } else { head = Int(params[0] >> 2 & 1) }
            delay = seek(to: target)
        }
        presentCylinder = target
        schedule(.interrupt, at: now + delay)
    }

    /// The heads move a cylinder per step pulse, and SPECIFY's step rate spaces the pulses:
    /// 16 − rate milliseconds at 500 kbit/s, in proportion at the other data rates.
    private mutating func seek(to target: Int) -> UInt64 {
        let distance = abs(target - cylinder)
        cylinder = target
        status.st0 |= 0x20
        let kilobits: UInt64 = [500, 300, 250, 1_000][Int(rate)]
        return UInt64(distance) * UInt64(16 - stepRate) * 500_000 / kilobits
    }

    /// Only drive 0 exists; any other drive ends the command at once as "not ready".
    private mutating func driveCheck(now: UInt64) -> Bool {
        let drive = params[0] & 3
        guard drive != 0 else { return true }
        let side = params[0] >> 2 & 1
        status = Status(st0: 0x40 | side << 2 | drive, st1: 4, st2: 0)
        results = [status.st0, 4, 0, 0, side, 0, 0]
        schedule(.interrupt, at: now + 1_000)
        return false
    }

    private mutating func validateMedia(writing: Bool) {
        if geometry.dataRate != rate { status.fail(4) }
        if writing, disk?.isWritable != true { status.fail(2) }
    }

    private mutating func beginTransfer(_ operation: Operation, now: UInt64) {
        guard driveCheck(now: now) else { return }
        status = Status()
        head = Int(params[0] >> 2 & 1)
        var delay: UInt64 = 0
        var job = Transfer(operation: operation, remaining: 0, fill: 0)
        let p = SIMD8<Int>(truncatingIfNeeded: params)
        if operation == .format {
            sector = 1
            job.remaining = p[2]
            job.fill = params[4]
            if p[1] != 2 || job.remaining == 0 || job.remaining > geometry.sectorsPerTrack { status.fail(4) }
        } else {
            if impliedSeek { delay = seek(to: p[1]) }
            sector = p[3]
            job.remaining = p[5] + 1 - sector
            if cylinder != p[1] || head != p[2] { status.fail(0, 0x10) }
            if p[4] != 2 || p[3] == 0 || job.remaining <= 0 { status.fail(4) }
        }
        validateMedia(writing: operation != .read)
        if status.failed {
            reply(at: operation == .format ? now : now + delay + geometry.sectorTime)
        } else {
            schedule(.transfer(job), at: now + delay + geometry.sectorTime)
        }
    }

    // MARK: Timed events

    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        deadline = nil
        switch work {
        case .idle: return
        case .poll, .interrupt: raise(&interrupts)
        case var .transfer(t):
            // Release the enum's copy so `t.buffer` is uniquely owned and grows in place.
            work = .idle
            let healthy = try step(&t, dma: &dma, ram: &ram, interrupts: &interrupts)
            if healthy, t.remaining > 0 || !t.buffer.isEmpty {
                schedule(.transfer(t), at: now + geometry.sectorTime)
            } else {
                postResult()
                raise(&interrupts)
            }
        }
    }

    /// Moves one slice of the transfer; false means it ended with an error.
    private mutating func step<DMA: FloppyDMA>(_ t: inout Transfer, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        switch t.operation {
        case .read:
            if t.buffer.isEmpty {
                guard let at = sectorOffset() else { return false }
                guard let data = disk?.read(at ..< at + 512) else { status.fail(4); return false }
                t.buffer = [UInt8](data)
                t.position = 0
                sectorDone(&t)
            }
            let before = t.position
            if hasDMA {
                var cursor = t.position
                let bytes = t.buffer
                try dma.floppyToMemory(nextByte: {
                    guard cursor < bytes.count else { return nil }
                    defer { cursor += 1 }
                    return bytes[cursor]
                }, ram: &ram, interrupts: &interrupts)
                t.position = cursor
            }
            guard t.position != before else { status.fail(0x10); return false }
            if t.position >= t.buffer.count { t.buffer = []; t.position = 0 }
            return true

        case .write, .format:
            if t.buffer.count < t.unit {
                let before = t.buffer.count
                if hasDMA {
                    var gathered: [UInt8] = []
                    swap(&gathered, &t.buffer)
                    let unit = t.unit
                    try dma.floppyFromMemory(accept: { byte in
                        guard gathered.count < unit else { return false }
                        gathered.append(byte)
                        return true
                    }, ram: ram, interrupts: &interrupts)
                    t.buffer = gathered
                }
                guard t.buffer.count != before else { status.fail(0x10); return false }
                return true
            }
            if t.operation == .format {
                let id = t.buffer.map(Int.init)
                sector = id[2]
                if id[0] != cylinder || id[1] != head || id[3] != 2 { status.fail(4) }
            }
            guard let at = sectorOffset(), let disk else { return false }
            let payload = t.operation == .format ? [UInt8](repeating: t.fill, count: 512) : t.buffer
            guard disk.write(payload, at: at) else {
                status.fail(disk.isWritable ? 4 : 2)
                return false
            }
            sectorDone(&t)
            t.buffer = []
            return true
        }
    }

    private mutating func sectorOffset() -> Int? {
        let spt = geometry.sectorsPerTrack
        if sector > spt { status.fail(0x80) }
        if sector == 0 || cylinder >= 80 || disk == nil { status.fail(4) }
        guard !status.failed else { return nil }
        return ((cylinder * 2 + head) * spt + sector - 1) * 512
    }

    private mutating func sectorDone(_ t: inout Transfer) {
        sector += 1
        t.remaining -= 1
        if t.remaining == 0, t.operation != .format {
            status.st0 = 0x40
            status.st1 |= 0x80
        }
    }
}

private enum Hex {
    static func byte(_ value: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(value >> 4)], digits[Int(value & 0xF)]])
    }
}
