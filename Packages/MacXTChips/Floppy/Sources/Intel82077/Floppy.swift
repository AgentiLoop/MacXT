// The Intel 82077 floppy disk controller of a NeXT board, and the register the boards put beside
// it.
//
// This file is the controller: its registers, what a command sets going, and what happens when
// that comes due. FloppyCommand.swift is the command set, Diskette.swift the disk and the drive,
// Results.swift how a command ends and FloppyDMA.swift the way to memory.
//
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
    public static let sizes = Density.allCases.map(\.byteCount)
    /// Microseconds from a reset released to the polling interrupt, unless CONFIGURE turns
    /// polling off first.
    public static let pollDelay: UInt64 = 10_000

    /// A command moving data, or looking for an address, under the head.
    private struct Transfer {
        enum Kind { case read, write, format(fill: UInt8) }
        var kind: Kind
        var head: Int
        /// The next sector; for a format, the addresses written so far.
        var sector: Int
        var last: Int
        var size: UInt8
        var impliedSeek = false
    }

    /// What is under way, and happens at `deadline`.
    private enum Task {
        case polling
        case seekEnd(UInt8)
        case sector(Transfer)
        case end(Transfer, Outcome)
    }

    /// A SEEK or RECALIBRATE keeps the drive busy until SENSE INTERRUPT STATUS has its status.
    private enum Seek { case none, moving, ended(UInt8) }

    /// What the reset of DOR and DSR puts back to its start; what SPECIFY set and the data rate
    /// stay.
    private struct Interface {
        var command: [UInt8] = []
        var results = ResultBytes()
        var task: Task?
        var seek = Seek.none
        /// The drives whose polling status has not been asked for.
        var polled: Range<UInt8> = 0..<0
        var impliedSeek = false
        var pollsDrives = true
        var interrupts = false

        /// A command executes: from its last byte to its result.
        var isExecuting: Bool {
            switch task {
            case .sector, .end: return true
            case .polling, .seekEnd, nil: return false
            }
        }
        /// A byte is wanted: nothing runs but the wait for the polling interrupt.
        var takesBytes: Bool {
            guard results.isEmpty else { return false }
            switch task {
            case .polling, nil: return true
            case .seekEnd, .sector, .end: return false
            }
        }
    }

    /// When `event` is next to be called; nil when nothing is under way.
    public private(set) var deadline: UInt64?

    private var drive: Drive
    private var interface = Interface()
    private var digitalOutput: UInt8 = 0
    private var rate = DataRate.kbit500
    private var stepRate = 0
    /// The board's DMA channel is the floppy's, and not the SCSI controller's.
    private var hasChannel = false

    public init(drive: Bool = true) { self.drive = Drive(isFitted: drive) }

    public var hasDrive: Bool { drive.isFitted }
    public var hasMedia: Bool { drive.disk != nil }
    private var isRunning: Bool { digitalOutput & 0x04 != 0 }

    // MARK: Disks and resets

    public mutating func insert(_ disk: Media) throws {
        guard let diskette = Diskette(disk) else { throw ImageError.size(disk.byteCount) }
        drive.disk = diskette
    }

    public mutating func eject() { drive.disk = nil }

    /// The board's reset: the chip's RESET pin.
    public mutating func reset(interrupts: inout UInt32) {
        let drive = drive
        self = Floppy()
        self.drive = drive
        showInterrupt(&interrupts)
    }

    private mutating func softwareReset(_ interrupts: inout UInt32) {
        interface = Interface()
        deadline = nil
        showInterrupt(&interrupts)
    }

    private mutating func leaveReset(_ now: UInt64) {
        if interface.pollsDrives { schedule(.polling, at: now + Self.pollDelay) }
    }

    private mutating func schedule(_ task: Task, at time: UInt64) {
        interface.task = task
        deadline = time
    }

    private mutating func setInterrupt(_ asserted: Bool, _ interrupts: inout UInt32) {
        interface.interrupts = asserted
        showInterrupt(&interrupts)
    }

    private func showInterrupt(_ interrupts: inout UInt32) {
        if interface.interrupts { interrupts |= Self.interrupt } else { interrupts &= ~Self.interrupt }
    }

    // MARK: Registers

    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0:
            // Status register A: the interrupt pin, and the drive cable's track 0, index and
            // write protect lines, which are low when they are active.
            return (interface.interrupts ? 0x80 : 0) | (drive.isAtTrack0 ? 0 : 0x10) | 0x04 | (drive.isWriteProtected ? 0 : 0x02)
        case 1:
            // Status register B: the two motor enables and drive select 0 of DOR.
            return 0xC0 | (digitalOutput & 0x01) << 5 | (digitalOutput >> 4) & 0x03
        case 2: return digitalOutput
        case 4: return mainStatus
        case 5:
            guard !interface.results.isEmpty else { return 0 }
            let byte = interface.results.next()
            if interface.results.isEmpty { setInterrupt(false, &interrupts) }
            return byte
        case 7:
            // Digital input register: the data rate, and bit 0 clear for the two high rates.
            return 0x78 | rate.rawValue << 1 | (rate.isHigh ? 0 : 1)
        case 8: return (drive.disk?.density.mediaCode ?? 0) | (drive.isFitted ? 0 : 0x04)
        default: return 0
        }
    }

    /// Bit 7 asks for a byte, bit 6 offers one, bit 4 says a command is not over, bit 0 that the
    /// drive's head moves.
    private var mainStatus: UInt8 {
        guard isRunning else { return 0 }
        if !interface.results.isEmpty { return 0xD0 }
        if interface.isExecuting { return 0x10 }
        var status: UInt8 = 0x80
        if !interface.command.isEmpty { status |= 0x10 }
        if case .none = interface.seek { return status }
        return status | 0x01
    }

    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let ran = isRunning
            digitalOutput = value
            if ran && !isRunning { softwareReset(&interrupts) }
            if !ran && isRunning { leaveReset(now) }
        case 4:
            rate = DataRate(bits: value)
            // The reset of DSR is over at once.
            if value & 0x80 != 0 && isRunning {
                softwareReset(&interrupts)
                leaveReset(now)
            }
        case 5: if isRunning { try accept(value, now, &interrupts) }
        case 7: rate = DataRate(bits: value)
        case 8:
            hasChannel = value & 0x40 != 0
            if value & 0x80 != 0 { eject() }
        default: break
        }
    }

    // MARK: Commands

    private mutating func accept(_ byte: UInt8, _ now: UInt64, _ interrupts: inout UInt32) throws {
        guard interface.takesBytes else { throw Unsupported.busy(byte) }
        guard let length = FloppyCommand.length(interface.command.first ?? byte) else { throw Unsupported.command(byte) }
        interface.command.append(byte)
        guard interface.command.count == length else { return }
        defer { interface.command.removeAll(keepingCapacity: true) }
        execute(try FloppyCommand(interface.command), now, &interrupts)
    }

    private mutating func execute(_ command: FloppyCommand, _ now: UInt64, _ interrupts: inout UInt32) {
        // Two turns of the disk go by before the chip gives up looking for an address.
        let givesUp = now + 2 * Drive.turn
        switch command {
        case let .specify(stepRate): self.stepRate = stepRate
        case .perpendicularMode: break
        case let .configure(impliedSeek, polling):
            interface.impliedSeek = impliedSeek
            interface.pollsDrives = polling
            if !polling, case .polling = interface.task {
                interface.task = nil
                deadline = nil
            }
        case .senseInterrupt: senseInterrupt(&interrupts)
        case .recalibrate:
            // With no drive nothing answers its 79 steps: seek end, equipment check.
            let steps = drive.seek(to: 0)
            move(steps: drive.isFitted ? steps : 79, status: drive.isFitted ? 0x20 : 0x70, now)
        case let .seek(cylinder): move(steps: drive.seek(to: cylinder), status: 0x20, now)

        case let .readID(head):
            let transfer = Transfer(kind: .read, head: head, sector: 1, last: 1, size: 2)
            if drive.canRead(at: rate) {
                schedule(.end(transfer, .normal), at: now + drive.sectorTime)
            } else {
                schedule(.end(transfer, .noAddressMark), at: givesUp)
            }

        case let .transfer(writing, head, address, last):
            let seeks = interface.impliedSeek
            let moving = seeks ? UInt64(drive.seek(to: address.cylinder)) * stepTime : 0
            let transfer = Transfer(kind: writing ? .write : .read, head: head, sector: address.sector, last: last,
                                    size: address.size, impliedSeek: seeks)
            if writing && drive.isWriteProtected {
                schedule(.end(transfer, .notWritable), at: now)
            } else if !drive.canRead(at: rate) {
                schedule(.end(transfer, .noAddressMark), at: givesUp + moving)
            } else if address.cylinder != drive.cylinder {
                schedule(.end(transfer, .wrongCylinder), at: givesUp + moving)
            } else if address.head != head || address.size != 2 {
                schedule(.end(transfer, .noSuchSector), at: givesUp + moving)
            } else {
                schedule(.sector(transfer), at: now + moving + drive.sectorTime)
            }

        case let .format(head, size, sectors, fill):
            let transfer = Transfer(kind: .format(fill: fill), head: head, sector: 0, last: sectors, size: size)
            if drive.isWriteProtected {
                schedule(.end(transfer, .notWritable), at: now)
            } else if !hasMedia {
                schedule(.end(transfer, .noAddressMark), at: givesUp)
            } else if sectors == 0 {
                schedule(.end(transfer, .normal), at: now + Drive.turn)
            } else {
                schedule(.sector(transfer), at: now + drive.sectorTime)
            }
        }
    }

    /// Microseconds a step takes: 16 less SPECIFY's rate, in milliseconds at 500 kbit/s.
    private var stepTime: UInt64 { UInt64((16 - stepRate) * 500_000 / rate.kilobits) }

    private mutating func move(steps: Int, status: UInt8, _ now: UInt64) {
        interface.seek = .moving
        schedule(.seekEnd(status), at: now + UInt64(steps) * stepTime)
    }

    /// Tells what the last interrupt that was no result was for.
    private mutating func senseInterrupt(_ interrupts: inout UInt32) {
        setInterrupt(false, &interrupts)
        let cylinder = UInt8(drive.cylinder)
        if case let .ended(status) = interface.seek {
            interface.seek = .none
            interface.results = ResultBytes(status, cylinder)
        } else if let polled = interface.polled.popFirst() {
            interface.results = ResultBytes(0xC0 | polled, cylinder)
        } else {
            interface.results = ResultBytes(0x80)
        }
    }

    // MARK: Time

    /// What `deadline` was set for.
    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard let task = interface.task, deadline != nil else { return }
        deadline = nil
        switch task {
        case .polling:
            interface.task = nil
            interface.polled = 0..<4
            setInterrupt(true, &interrupts)
        case let .seekEnd(status):
            interface.task = nil
            interface.seek = .ended(status)
            setInterrupt(true, &interrupts)
        case let .end(transfer, outcome): end(transfer, outcome, &interrupts)
        case var .sector(transfer):
            if let outcome = try passSector(&transfer, &dma, &ram, &interrupts) {
                end(transfer, outcome, &interrupts)
            } else {
                schedule(.sector(transfer), at: now + drive.sectorTime)
            }
        }
    }

    /// The result phase: seven bytes and the interrupt.
    private mutating func end(_ transfer: Transfer, _ outcome: Outcome, _ interrupts: inout UInt32) {
        interface.task = nil
        interface.results = ResultBytes((outcome.isNormal ? 0 : 0x40) | (transfer.impliedSeek ? 0x20 : 0) | UInt8(transfer.head) << 2,
                                        outcome.status1, outcome.status2, UInt8(drive.cylinder), UInt8(transfer.head),
                                        UInt8(truncatingIfNeeded: transfer.sector), transfer.size)
        setInterrupt(true, &interrupts)
    }

    /// One sector of the transfer passes the head. Answers how the command ends, if it does here.
    private func passSector<DMA: FloppyDMA>(_ transfer: inout Transfer, _ dma: inout DMA, _ ram: inout [UInt8],
                                            _ interrupts: inout UInt32) throws -> Outcome? {
        guard let disk = drive.disk else { return .noAddressMark }
        if case let .format(fill) = transfer.kind {
            guard let bytes = try fromMemory(4, &dma, ram, &interrupts) else { return .overrun }
            let address = FloppyCommand.SectorAddress(bytes)
            // A sector the image has on this track is filled; an address it does not have, or a
            // data rate that is not the disk's, leaves nothing.
            if drive.canRead(at: rate), address.cylinder == drive.cylinder, address.head == transfer.head, address.size == 2,
               let offset = disk.offset(cylinder: address.cylinder, head: address.head, sector: address.sector),
               !disk.media.write([UInt8](repeating: fill, count: Density.sectorBytes), at: offset) {
                return .notWritable
            }
            transfer.sector += 1
            return transfer.sector == transfer.last ? .normal : nil
        }

        guard let offset = disk.offset(cylinder: drive.cylinder, head: transfer.head, sector: transfer.sector) else {
            return .noSuchSector        // the address has run off the track
        }
        if case .write = transfer.kind {
            guard let bytes = try fromMemory(Density.sectorBytes, &dma, ram, &interrupts) else { return .overrun }
            guard disk.media.write(bytes, at: offset) else { return .notWritable }
        } else {
            guard let data = disk.media.read(offset..<(offset + Density.sectorBytes)) else { return .dataError }
            guard try toMemory(data, &dma, &ram, &interrupts) else { return .overrun }
        }
        transfer.sector += 1
        return transfer.sector - 1 == transfer.last ? .endOfCylinder : nil
    }

    // MARK: The DMA channel

    /// Bytes to memory; false when the channel does not take them all.
    private func toMemory<DMA: FloppyDMA>(_ data: Data, _ dma: inout DMA, _ ram: inout [UInt8],
                                          _ interrupts: inout UInt32) throws -> Bool {
        guard hasChannel else { return false }
        return try data.withUnsafeBytes { data in
            var sent = 0
            while sent < data.count {
                let before = sent
                try dma.floppyToMemory(nextBytes: { room in
                    let count = min(room, 16, data.count - sent)
                    defer { sent += count }
                    if data.count - sent >= 16 { return (data.loadUnaligned(fromByteOffset: sent, as: SIMD16<UInt8>.self), count) }
                    var bytes = SIMD16<UInt8>.zero
                    for index in 0..<count { bytes[index] = data[sent + index] }
                    return (bytes, count)
                }, ram: &ram, interrupts: &interrupts)
                if sent == before { return false }
            }
            return true
        }
    }

    /// Bytes from memory; nil when the channel does not have them all.
    private func fromMemory<DMA: FloppyDMA>(_ count: Int, _ dma: inout DMA, _ ram: [UInt8],
                                            _ interrupts: inout UInt32) throws -> [UInt8]? {
        guard hasChannel else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        while bytes.count < count {
            let before = bytes.count
            try dma.floppyFromMemory(acceptBytes: { offered, held in
                let taken = min(held, count - bytes.count)
                withUnsafeBytes(of: offered) { bytes.append(contentsOf: $0[..<taken]) }
                return taken
            }, ram: ram, interrupts: &interrupts)
            if bytes.count == before { return nil }
        }
        return bytes
    }
}
