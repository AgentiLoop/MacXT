// Manual: Intel 82077SL CHMOS Single-Chip Floppy Disk Controller data sheet (290410-001, May
//   1991; the 82077AA's register set and commands): the registers of the PS/2 register set
//   (2.1), the resets (2.2), the phases of a command (5.0), the commands SPECIFY, RECALIBRATE,
//   SENSE INTERRUPT STATUS, SEEK, READ ID, READ DATA, WRITE DATA, FORMAT TRACK, PERPENDICULAR
//   MODE and CONFIGURE (6.0), the status registers (7.0) and drive polling (8.4). The media
//   codes of NeXT's drive: NeXT's bsd/dev/fd_extern.h (FD_MID_...).
// Which of the data sheet's commands are modelled, what the guests were measured to use, the
//   board's own register and what is assumed: this module's CLEANROOM_SPEC.md, Part 4.

import EmulatorMedia
import Foundation

/// The board's DMA channel as the controller uses it during a transfer.
public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}

/// The 82077 of a NeXT board with its one 3.5-inch drive, or with no drive attached, and the
/// register NeXT's boards put beside the chip.
public struct Floppy {
    /// Where the module stops instead of guessing.
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        /// A command of the data sheet's that no guest was seen to give.
        case command(UInt8)
        /// A byte for the FIFO while a command is executing or its result is unread.
        case busy(UInt8)
        /// A command for a drive other than drive 0.
        case drive(UInt8)
        /// SPECIFY asking for transfers without DMA.
        case nonDMA
        public var description: String {
            switch self {
            case let .command(byte): return String(format: "Unimplemented floppy command $%02X", byte)
            case let .busy(byte): return String(format: "Unimplemented floppy FIFO write $%02X during a command", byte)
            case let .drive(number): return "Unimplemented floppy drive \(number)"
            case .nonDMA: return "Unimplemented floppy transfers without DMA"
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
    /// 80 cylinders of two sides with 9, 18 or 36 sectors of 512 bytes a track.
    public static let sizes = [737_280, 1_474_560, 2_949_120]
    /// Microseconds from a reset released to the polling interrupt, unless CONFIGURE turns
    /// polling off first.
    public static let pollDelay: UInt64 = 10_000
    /// Microseconds a disk takes to turn once: 300 turns a minute.
    static let revolution: UInt64 = 200_000
    private static let cylinders = 80

    /// The bytes a command is made of, its first included: the ten commands the guests give.
    private static let lengths: [UInt8: Int] = [
        0x03: 3, 0x07: 2, 0x08: 1, 0x0F: 3, 0x12: 2, 0x13: 4, 0x4A: 2, 0x45: 9, 0x46: 9, 0x4D: 6,
    ]
    /// The data rates DSR and CCR select, in kilobits a second.
    private static let kilobits = [500, 300, 250, 1000]

    public let hasDrive: Bool
    public var hasMedia: Bool { disk != nil }
    /// When `event` is next to be called; nil when nothing is under way.
    public private(set) var deadline: UInt64?

    private var disk: Media?
    private var cylinder = 0

    // Registers.
    private var output: UInt8 = 0
    private var rate = 0
    private var dmaRouted = false

    // What commands have set.
    private var stepRate = 0
    private var impliedSeek = false
    private var polling = true

    // The command interface.
    private var command: [UInt8] = []
    private var results: [UInt8] = []
    private var executing = false
    private var line = false
    private var seekStatus: UInt8?
    private var pollStatus: [UInt8] = []
    private var driveBusy = false

    private enum Kind { case read, write, format }
    private struct Transfer {
        var kind: Kind
        var head: Int
        var sector: Int
        var last: Int
        var size: UInt8
        var fill: UInt8 = 0
        var seekEnd = false
    }
    private var transfer: Transfer?
    private enum Work: Equatable {
        case polling
        case seekEnd(UInt8)
        case sector
        case end(UInt8, UInt8)
        case identified
    }
    private var work: Work?

    public init(drive: Bool = true) { hasDrive = drive }

    private var running: Bool { output & 0x04 != 0 }
    /// Sectors on a track of the disk in the drive.
    private var sectors: Int { disk.map { $0.byteCount / (Self.cylinders * 2 * 512) } ?? 0 }
    /// The disk's tracks can be read at the data rate selected.
    private var readable: Bool {
        guard cylinder < Self.cylinders else { return false }
        switch sectors {
        case 9: return rate == 2
        case 18: return rate == 0
        case 36: return rate == 3
        default: return false
        }
    }
    private var perSectorTicks: UInt64 { Self.revolution / UInt64(max(sectors, 9)) }
    private var protected: Bool { disk.map { !$0.isWritable } ?? false }
    /// NeXT's media codes: 3 for a 1 MB disk (720 KB formatted), 2 for 2 MB, 1 for 4 MB.
    private var mediaCode: UInt8 {
        switch sectors {
        case 9: return 3
        case 18: return 2
        case 36: return 1
        default: return 0
        }
    }

    // MARK: Disks and resets

    public mutating func insert(_ disk: Media) throws {
        guard Self.sizes.contains(disk.byteCount) else { throw ImageError.size(disk.byteCount) }
        self.disk = disk
    }
    public mutating func eject() { disk = nil }

    /// The board's reset: the chip's RESET pin. The drive keeps its disk and its head position.
    public mutating func reset(interrupts: inout UInt32) {
        var fresh = Floppy(drive: hasDrive)
        fresh.disk = disk
        fresh.cylinder = cylinder
        self = fresh
        interrupts &= ~Self.interrupt
    }

    /// The reset of DOR and DSR: the command interface and what CONFIGURE set go back to their
    /// start; what SPECIFY set and the data rate stay.
    private mutating func softwareReset(_ interrupts: inout UInt32) {
        command.removeAll(keepingCapacity: true)
        results.removeAll(keepingCapacity: true)
        executing = false
        transfer = nil
        seekStatus = nil
        pollStatus.removeAll()
        driveBusy = false
        impliedSeek = false
        polling = true
        work = nil
        deadline = nil
        lower(&interrupts)
    }
    private mutating func leaveReset(_ now: UInt64) {
        if polling { schedule(.polling, now + Self.pollDelay) }
    }

    private mutating func schedule(_ work: Work, _ when: UInt64) {
        self.work = work
        deadline = when
    }
    private mutating func raise(_ interrupts: inout UInt32) {
        line = true
        interrupts |= Self.interrupt
    }
    private mutating func lower(_ interrupts: inout UInt32) {
        line = false
        interrupts &= ~Self.interrupt
    }

    // MARK: Registers

    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0:
            // Status register A: the interrupt pin, and the drive cable's track 0, index and
            // write protect lines, which are low when they are active.
            let atTrack0 = hasDrive && cylinder == 0
            return (line ? 0x80 : 0) | (atTrack0 ? 0 : 0x10) | 0x04 | (protected ? 0 : 0x02)
        case 1:
            // Status register B: the two motor enables and drive select 0 of DOR.
            return 0xC0 | (output & 0x01) << 5 | (output >> 4) & 0x03
        case 2: return output
        case 4:
            guard running else { return 0 }
            if !results.isEmpty { return 0xD0 }
            if executing { return 0x10 }
            return 0x80 | (command.isEmpty ? 0 : 0x10) | (driveBusy ? 0x01 : 0)
        case 5:
            guard !results.isEmpty else { return 0 }
            let byte = results.removeFirst()
            if results.isEmpty { lower(&interrupts) }
            return byte
        case 7:
            // Digital input register: the data rate, and bit 0 clear for the two high rates.
            return 0x78 | UInt8(rate) << 1 | (rate == 0 || rate == 3 ? 0 : 1)
        case 8: return mediaCode | (hasDrive ? 0 : 0x04)
        default: return 0
        }
    }

    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let was = running
            output = value
            if was && !running { softwareReset(&interrupts) }
            if !was && running { leaveReset(now) }
        case 4:
            rate = Int(value & 3)
            if value & 0x80 != 0 && running {
                softwareReset(&interrupts)
                leaveReset(now)
            }
        case 5: if running { try accept(value, now, &interrupts) }
        case 7: rate = Int(value & 3)
        case 8:
            dmaRouted = value & 0x40 != 0
            if value & 0x80 != 0 { eject() }
        default: break
        }
    }

    // MARK: Commands

    private mutating func accept(_ byte: UInt8, _ now: UInt64, _ interrupts: inout UInt32) throws {
        guard !executing, results.isEmpty, work == nil || work == .polling else { throw Unsupported.busy(byte) }
        if command.isEmpty && Self.lengths[byte] == nil { throw Unsupported.command(byte) }
        command.append(byte)
        guard command.count == Self.lengths[command[0]] else { return }
        let bytes = command
        command.removeAll(keepingCapacity: true)
        try execute(bytes, now, &interrupts)
    }

    private func stepTime() -> UInt64 { UInt64((16 - stepRate) * 500_000 / Self.kilobits[rate]) }

    private mutating func execute(_ bytes: [UInt8], _ now: UInt64, _ interrupts: inout UInt32) throws {
        switch bytes[0] {
        case 0x03:
            if bytes[2] & 1 != 0 { throw Unsupported.nonDMA }
            stepRate = Int(bytes[1] >> 4)
        case 0x12: break
        case 0x13:
            impliedSeek = bytes[2] & 0x40 != 0
            polling = bytes[2] & 0x10 == 0
            if !polling && work == .polling {
                work = nil
                deadline = nil
            }
        case 0x08:
            lower(&interrupts)
            if let status = seekStatus {
                seekStatus = nil
                driveBusy = false
                results = [status, UInt8(truncatingIfNeeded: cylinder)]
            } else if !pollStatus.isEmpty {
                results = [pollStatus.removeFirst(), UInt8(truncatingIfNeeded: cylinder)]
            } else {
                results = [0x80]
            }
        case 0x07, 0x0F:
            try onlyDrive0(bytes[1])
            let recalibrate = bytes[0] == 0x07
            let target = recalibrate ? 0 : Int(bytes[2])
            // With no drive nothing answers a recalibrate's 79 steps: seek end, equipment check.
            let lost = recalibrate && !hasDrive
            let steps = lost ? 79 : abs(target - cylinder)
            cylinder = target
            driveBusy = true
            schedule(.seekEnd(lost ? 0x70 : 0x20), now + UInt64(steps) * stepTime())
        case 0x4A:
            try onlyDrive0(bytes[1])
            executing = true
            transfer = Transfer(kind: .read, head: Int(bytes[1] >> 2 & 1), sector: 1, last: 1, size: 2)
            if readable { schedule(.identified, now + perSectorTicks) }
            else { schedule(.end(0x01, 0), now + 2 * Self.revolution) }
        case 0x45, 0x46:
            try onlyDrive0(bytes[1])
            executing = true
            var moving: UInt64 = 0
            if impliedSeek {
                moving = UInt64(abs(Int(bytes[2]) - cylinder)) * stepTime()
                cylinder = Int(bytes[2])
            }
            let head = Int(bytes[1] >> 2 & 1)
            transfer = Transfer(kind: bytes[0] == 0x46 ? .read : .write, head: head, sector: Int(bytes[4]),
                                last: Int(bytes[6]), size: bytes[5], seekEnd: impliedSeek)
            if bytes[0] == 0x45 && protected {
                schedule(.end(0x02, 0), now)
            } else if !readable {
                schedule(.end(0x01, 0), now + moving + 2 * Self.revolution)
            } else if Int(bytes[2]) != cylinder || Int(bytes[3]) != head || bytes[5] != 2 {
                // No sector of the track carries the address asked for.
                schedule(.end(0x04, Int(bytes[2]) != cylinder ? 0x10 : 0), now + moving + 2 * Self.revolution)
            } else {
                schedule(.sector, now + moving + perSectorTicks)
            }
        case 0x4D:
            try onlyDrive0(bytes[1])
            executing = true
            transfer = Transfer(kind: .format, head: Int(bytes[1] >> 2 & 1), sector: 0, last: Int(bytes[3]),
                                size: bytes[2], fill: bytes[5])
            if protected { schedule(.end(0x02, 0), now) }
            else if disk == nil { schedule(.end(0x01, 0), now + 2 * Self.revolution) }
            else if transfer!.last == 0 { schedule(.end(0, 0), now + Self.revolution) }
            else { schedule(.sector, now + perSectorTicks) }
        default: throw Unsupported.command(bytes[0])
        }
    }

    private func onlyDrive0(_ byte: UInt8) throws {
        if byte & 3 != 0 { throw Unsupported.drive(byte & 3) }
    }

    /// The result phase of a transfer: seven bytes and the interrupt.
    private mutating func finish(_ st1: UInt8, _ st2: UInt8, _ interrupts: inout UInt32) {
        guard let done = transfer else { return }
        let st0: UInt8 = (st1 | st2 != 0 ? 0x40 : 0) | (done.seekEnd ? 0x20 : 0) | UInt8(done.head) << 2
        results = [st0, st1, st2, UInt8(truncatingIfNeeded: cylinder), UInt8(done.head),
                   UInt8(truncatingIfNeeded: done.sector), done.size]
        transfer = nil
        executing = false
        raise(&interrupts)
    }

    // MARK: Time

    /// What `deadline` was set for.
    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard let due = work else { return }
        work = nil
        deadline = nil
        switch due {
        case .polling:
            pollStatus = [0xC0, 0xC1, 0xC2, 0xC3]
            raise(&interrupts)
        case let .seekEnd(status):
            seekStatus = status
            raise(&interrupts)
        case let .end(st1, st2):
            finish(st1, st2, &interrupts)
        case .identified:
            finish(0, 0, &interrupts)
        case .sector:
            try moveSector(now, &dma, &ram, &interrupts)
        }
    }

    /// One sector of the transfer under way passes the head.
    private mutating func moveSector<DMA: FloppyDMA>(_ now: UInt64, _ dma: inout DMA, _ ram: inout [UInt8],
                                                     _ interrupts: inout UInt32) throws {
        guard var moving = transfer else { return }
        guard let disk else {
            finish(0x01, 0, &interrupts)
            return
        }
        let track = (cylinder * 2 + moving.head) * sectors
        switch moving.kind {
        case .read, .write:
            guard (1...sectors).contains(moving.sector) else {
                // The address has run off the track: no such sector.
                finish(0x04, 0, &interrupts)
                return
            }
            let offset = (track + moving.sector - 1) * 512
            if moving.kind == .read {
                guard let data = disk.read(offset..<(offset + 512)) else {
                    finish(0x20, 0x20, &interrupts)
                    return
                }
                guard try toMemory([UInt8](data), &dma, &ram, &interrupts) else {
                    finish(0x10, 0, &interrupts)
                    return
                }
            } else {
                guard let data = try fromMemory(512, &dma, ram, &interrupts) else {
                    finish(0x10, 0, &interrupts)
                    return
                }
                guard disk.write(data, at: offset) else {
                    finish(0x02, 0, &interrupts)
                    return
                }
            }
            moving.sector += 1
            transfer = moving
            // The board gives the chip no terminal count: the command ends at the last sector
            // asked for, as an end of cylinder.
            if moving.sector - 1 == moving.last { finish(0x80, 0, &interrupts) }
            else { schedule(.sector, now + perSectorTicks) }
        case .format:
            guard let id = try fromMemory(4, &dma, ram, &interrupts) else {
                finish(0x10, 0, &interrupts)
                return
            }
            // A sector the image has on this track is filled; an address it does not have,
            // or a data rate that is not the disk's, leaves nothing.
            if readable, Int(id[0]) == cylinder, Int(id[1]) == moving.head, (1...sectors).contains(Int(id[2])), id[3] == 2 {
                guard disk.write([UInt8](repeating: moving.fill, count: 512), at: (track + Int(id[2]) - 1) * 512) else {
                    finish(0x02, 0, &interrupts)
                    return
                }
            }
            moving.sector += 1
            transfer = moving
            if moving.sector == moving.last { finish(0, 0, &interrupts) }
            else { schedule(.sector, now + perSectorTicks) }
        }
    }

    /// Bytes to memory through the DMA channel; false when the channel does not take them all.
    private func toMemory<DMA: FloppyDMA>(_ bytes: [UInt8], _ dma: inout DMA, _ ram: inout [UInt8],
                                          _ interrupts: inout UInt32) throws -> Bool {
        guard dmaRouted else { return false }
        var sent = 0
        while sent < bytes.count {
            let before = sent
            try dma.floppyToMemory(nextByte: {
                guard sent < bytes.count else { return nil }
                sent += 1
                return bytes[sent - 1]
            }, ram: &ram, interrupts: &interrupts)
            if sent == before { return false }
        }
        return true
    }

    /// Bytes from memory through the DMA channel; nil when the channel does not have them all.
    private func fromMemory<DMA: FloppyDMA>(_ count: Int, _ dma: inout DMA, _ ram: [UInt8],
                                            _ interrupts: inout UInt32) throws -> [UInt8]? {
        guard dmaRouted else { return nil }
        var bytes: [UInt8] = []
        while bytes.count < count {
            let before = bytes.count
            try dma.floppyFromMemory(accept: { byte in
                guard bytes.count < count else { return false }
                bytes.append(byte)
                return true
            }, ram: ram, interrupts: &interrupts)
            if bytes.count == before { return nil }
        }
        return bytes
    }
}
