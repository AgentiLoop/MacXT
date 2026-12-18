// Manual: Intel 82077AA CHMOS Single-Chip Floppy Disk Controller data sheet: registers SRA, SRB,
//   DOR, MSR/DSR, FIFO and DIR/CCR; commands SPECIFY (03h), WRITE DATA (05h), READ DATA (06h),
//   RECALIBRATE (07h), SENSE INTERRUPT STATUS (08h), READ ID (0Ah), FORMAT TRACK (0Dh), SEEK (0Fh),
//   PERPENDICULAR MODE (12h) and CONFIGURE (13h); step time from SPECIFY.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

import EmulatorMedia
import Foundation

public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}

public struct Floppy {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case pretrack(UInt8)
        public var description: String {
            switch self {
            case let .command(byte): return String(format: "Unimplemented floppy command $%02X", byte)
            case let .pretrack(track): return "Unimplemented floppy write precompensation track \(track)"
            }
        }
    }
    public enum ImageError: Error, CustomStringConvertible {
        case size(Int)
        public var description: String {
            switch self {
            case let .size(count):
                let formatter = NumberFormatter()
                formatter.numberStyle = .decimal
                formatter.groupingSeparator = ","
                formatter.groupingSize = 3
                return "A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not " + formatter.string(from: NSNumber(value: count))!
            }
        }
    }
    public static let interrupt: UInt32 = 0x80
    public static let sizes = [737_280, 1_474_560, 2_949_120]
    public var hasMedia: Bool { disk != nil }
    public private(set) var hasDMA = false
    public private(set) var deadline: UInt64?
    private var disk: Media?
    private var output: UInt8 = 0
    private var motor = false
    private var rate = 0
    private var stepRate = 0
    private var implied = false
    private var cylinder = 0
    private var head = 0
    private var sector = 0
    private var seekCylinder: UInt8 = 0
    private var status: UInt8 = 0
    private var st0: UInt8 = 0
    private var st1: UInt8 = 0
    private var st2: UInt8 = 0
    private var pending = false
    private var command: UInt8?
    private var parameters: [UInt8] = []
    private var needed = 0
    private var results: [UInt8] = []
    private enum Work { case poll, interrupt, read, write, format }
    private var work: Work?
    private var remaining = 0
    private var fill: UInt8 = 0
    private var buffer: [UInt8] = []
    private var consumed = 0
    private var geometry: Int { disk.map { $0.byteCount / (80 * 2 * 512) } ?? 0 }
    private var sectorTime: UInt64 { geometry == 0 ? 1000 : UInt64(200000 / geometry) }
    private var mediaID: UInt8 { geometry == 9 ? 3 : (geometry == 18 ? 2 : (geometry == 36 ? 1 : 0)) }

    public init() {}
    public mutating func insert(_ disk: Media) throws {
        guard Self.sizes.contains(disk.byteCount) else { throw ImageError.size(disk.byteCount) }
        self.disk = disk
        motor = false
        cylinder = 0; head = 0; sector = 0
    }
    public mutating func eject() { disk = nil; motor = false }
    private mutating func acknowledge(_ interrupts: inout UInt32) {
        pending = false
        interrupts &= ~Self.interrupt
    }
    private mutating func abandon(_ interrupts: inout UInt32) {
        acknowledge(&interrupts)
        command = nil
        parameters.removeAll(keepingCapacity: true)
        results.removeAll(keepingCapacity: true)
        work = nil
        deadline = nil
        buffer.removeAll(keepingCapacity: true)
        consumed = 0
        status &= ~0x4F
        st0 = 0; st1 = 0; st2 = 0
    }
    public mutating func reset(interrupts: inout UInt32) {
        abandon(&interrupts)
        output = 0
        motor = false
        seekCylinder = 0
    }
    private mutating func schedule(_ work: Work, _ when: UInt64) {
        self.work = work
        deadline = when
    }
    private mutating func poll(_ now: UInt64) {
        status = 0x80
        schedule(.poll, now + 1_000_000)
    }
    private mutating func raise(_ interrupts: inout UInt32) {
        deadline = nil
        work = nil
        pending = true
        interrupts |= Self.interrupt
        status = results.isEmpty ? 0x80 : 0xC0
    }
    private mutating func result() {
        results = [st0 | UInt8(head << 2), st1, st2, UInt8(truncatingIfNeeded: cylinder), UInt8(head), UInt8(truncatingIfNeeded: sector), disk == nil ? 0 : 2]
    }
    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0: return (pending ? 0x80 : 0) | (output & 3 == 0 && disk != nil && !disk!.isWritable ? 0 : 2)
        case 1: return 0xC0
        case 2: return (output & 15) | (motor ? 0x10 : 0)
        case 4: return status
        case 5:
            let byte = results.isEmpty ? 0 : results.removeFirst()
            if results.isEmpty { status = (status & ~0x40) | 0x80; acknowledge(&interrupts) }
            return byte
        case 8: return output & 3 == 0 ? mediaID : 4
        default: return 0
        }
    }
    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let changed = output ^ value
            output = value
            if changed & 4 != 0 {
                abandon(&interrupts)
                if value & 4 != 0 { poll(now) }
            }
            if changed & 0xF0 != 0 && value & 3 == 0 { motor = value & 0x10 != 0 }
        case 4:
            if value & 0x80 != 0 { abandon(&interrupts); poll(now) }
        case 5:
            status |= 0x80
            if command == nil {
                command = value
                parameters.removeAll(keepingCapacity: true)
                switch value & 31 {
                case 4, 7, 10, 18: needed = 1
                case 3, 15: needed = 2
                case 19: needed = 3
                case 13: needed = 5
                case 2, 5, 6, 9, 12, 17, 22, 25, 29: needed = 8
                default: needed = 0
                }
            } else { parameters.append(value) }
            if parameters.count == needed {
                let byte = command!
                command = nil
                try execute(byte, now, &interrupts)
            }
        case 7: rate = Int(value & 3)
        case 8:
            hasDMA = value & 0x40 != 0
            if value & 0x20 != 0 { reset(interrupts: &interrupts) }
            if value & 0x80 != 0 && output & 3 == 0 { eject() }
        default: break
        }
    }
    private mutating func seek(_ target: Int) -> UInt64 {
        let rates = [500, 300, 250, 1000]
        let delay = abs(target - cylinder) * ((16 - stepRate) * 500000 / rates[rate])
        cylinder = target
        st0 |= 0x20
        return UInt64(delay)
    }
    private mutating func fail(_ first: UInt8, _ second: UInt8 = 0) {
        st0 |= 0x40
        st1 |= first
        st2 |= second
    }
    private mutating func driveCheck(_ now: UInt64) -> Bool {
        let value = parameters[0]
        guard value & 3 != 0 else { return true }
        let h = (value >> 2) & 1
        st0 = 0x40 | (h << 2) | (value & 3)
        st1 = 4; st2 = 0
        results = [st0, 4, 0, 0, h, 0, 0]
        schedule(.interrupt, now + 1000)
        return false
    }
    private mutating func mediaCheck(writing: Bool) {
        let required = geometry == 9 ? 2 : (geometry == 18 ? 0 : (geometry == 36 ? 3 : -1))
        if rate != required { fail(4) }
        if writing && !(disk?.isWritable ?? false) { fail(2) }
    }
    private mutating func execute(_ byte: UInt8, _ now: UInt64, _ interrupts: inout UInt32) throws {
        switch byte & 31 {
        case 3: stepRate = Int(parameters[0] >> 4)
        case 7, 15:
            let recalibrate = byte & 31 == 7
            if !recalibrate && byte & 0x80 != 0 { throw Unsupported.command(byte) }
            let drive = parameters[0] & 3
            if recalibrate && drive != 0 { return }
            let target = recalibrate ? 0 : Int(parameters[1])
            st0 = 0x20; st1 = 0; st2 = 0
            var delay: UInt64 = 0
            if drive == 0 {
                if recalibrate { status |= 1 } else { head = Int((parameters[0] >> 2) & 1) }
                delay = seek(target)
            }
            seekCylinder = UInt8(target)
            schedule(.interrupt, now + delay)
        case 8:
            acknowledge(&interrupts)
            results = [st0, seekCylinder]
            status |= 0xC0
        case 10:
            guard driveCheck(now) else { return }
            head = Int((parameters[0] >> 2) & 1)
            st0 = 0; st1 = 0; st2 = 0
            mediaCheck(writing: false)
            result()
            schedule(.interrupt, now + sectorTime)
        case 18: break
        case 19:
            if parameters[2] != 0 { throw Unsupported.pretrack(parameters[2]) }
            implied = parameters[1] & 0x40 != 0
            if parameters[1] & 0x10 != 0 && work == .poll { work = nil; deadline = nil }
        case 5, 6, 13:
            guard driveCheck(now) else { return }
            st0 = 0; st1 = 0; st2 = 0
            head = Int((parameters[0] >> 2) & 1)
            var delay: UInt64 = 0
            let formatting = byte & 31 == 13
            if formatting {
                sector = 1
                remaining = Int(parameters[2])
                fill = parameters[4]
                if parameters[1] != 2 || remaining == 0 || remaining > geometry { fail(4) }
            } else {
                if implied { delay = seek(Int(parameters[1])) }
                sector = Int(parameters[3])
                remaining = Int(parameters[5]) - sector + 1
                if cylinder != Int(parameters[1]) || head != Int(parameters[2]) { fail(0, 0x10) }
                if parameters[4] != 2 || sector == 0 || remaining <= 0 { fail(4) }
            }
            mediaCheck(writing: byte & 31 != 6)
            buffer.removeAll(keepingCapacity: true)
            consumed = 0
            if st0 & 0x40 != 0 {
                result()
                schedule(.interrupt, formatting ? now : now + delay + sectorTime)
            } else { schedule(formatting ? .format : (byte & 31 == 6 ? .read : .write), now + delay + sectorTime) }
        case 2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29: throw Unsupported.command(byte)
        default:
            st0 = 0x80
            results = [0x80]
            schedule(.interrupt, now + 1000)
        }
    }
    private mutating func location() -> Int? {
        if sector > geometry { fail(0x80); return nil }
        if sector == 0 || cylinder >= 80 || disk == nil { fail(4); return nil }
        return ((cylinder * 2 + head) * geometry + sector - 1) * 512
    }
    private mutating func finishSector(formatting: Bool) {
        sector += 1
        remaining -= 1
        if remaining == 0 {
            if formatting { st0 = 0 }
            else { st0 = 0x40; st1 |= 0x80 }
        }
    }
    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        deadline = nil
        guard let current = work else { return }
        if current == .poll || current == .interrupt { raise(&interrupts); return }
        var finished = false
        if current == .read {
            if buffer.isEmpty {
                if let offset = location(), let bytes = disk?.read(offset..<(offset + 512)) {
                    buffer = Array(bytes)
                    consumed = 0
                    finishSector(formatting: false)
                } else {
                    if st1 == 0 { fail(4) }
                    finished = true
                }
            }
            if !finished {
                let before = consumed
                if hasDMA {
                    try dma.floppyToMemory(nextByte: {
                        guard consumed < buffer.count else { return nil }
                        defer { consumed += 1 }
                        return buffer[consumed]
                    }, ram: &ram, interrupts: &interrupts)
                }
                if consumed == before { fail(0x10); finished = true }
                if consumed == buffer.count { buffer.removeAll(keepingCapacity: true); consumed = 0 }
                if remaining == 0 && buffer.isEmpty { finished = true }
            }
        } else {
            let formatting = current == .format
            let count = formatting ? 4 : 512
            if buffer.count < count {
                let before = buffer.count
                if hasDMA {
                    try dma.floppyFromMemory(accept: { byte in
                        guard buffer.count < count else { return false }
                        buffer.append(byte)
                        return true
                    }, ram: ram, interrupts: &interrupts)
                }
                if buffer.count == before { fail(0x10); finished = true }
            } else {
                if formatting {
                    sector = Int(buffer[2])
                    if Int(buffer[0]) != cylinder || Int(buffer[1]) != head || buffer[3] != 2 { fail(4); finished = true }
                }
                if !finished {
                    if let offset = location() {
                        let bytes = formatting ? [UInt8](repeating: fill, count: 512) : buffer
                        if disk?.write(bytes, at: offset) == true {
                            finishSector(formatting: formatting)
                            buffer.removeAll(keepingCapacity: true)
                            finished = remaining == 0
                        } else { fail(disk?.isWritable == false ? 2 : 4); finished = true }
                    } else { finished = true }
                }
            }
        }
        if finished { result(); raise(&interrupts) }
        else { schedule(current, now + sectorTime) }
    }
}
