import Foundation

/// Intel 82077AA floppy controller ($02014100–$02014107) with one 3.5-inch drive as
/// drive 0, and the board's floppy control/status byte ($02014108). The registers, the
/// command phases and the reset behaviour are Intel's own, from the 82077SL data sheet
/// (order number 290410-001, §2 and §6); the control/status byte and the drive's
/// placement are NeXT's, and the command set modelled is what NeXTSTEP 3.3 and the ROM
/// actually use.
///
/// A disk is an image of 720 KiB, 1.44 MiB or 2.88 MiB: 80 cylinders, two sides and 9, 18
/// or 36 sectors of 512 bytes. Sector data moves through the SCSI DMA channel, which the
/// control byte's bit $40 hands to the floppy controller. READ DATA, WRITE DATA, FORMAT
/// TRACK, READ ID, RECALIBRATE, SEEK, SENSE INTERRUPT STATUS, SPECIFY, CONFIGURE and
/// PERPENDICULAR MODE are modeled; the other commands of the chip throw `Unsupported`.
struct Floppy {
    enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8), pretrack(UInt8)

        var description: String {
            switch self {
            case .command(let command): String(format: "Unimplemented floppy command $%02X", command)
            case .pretrack(let value): String(format: "Unimplemented floppy write precompensation track %d", value)
            }
        }
    }

    enum ImageError: Error, CustomStringConvertible {
        case size(Int)

        var description: String {
            "A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not \(Self.grouped(size))"
        }

        private var size: Int { if case .size(let size) = self { size } else { 0 } }
        private static func grouped(_ value: Int) -> String {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.groupingSeparator = ","
            return formatter.string(from: value as NSNumber) ?? "\(value)"
        }
    }

    /// The board's interrupt status bit.
    static let interrupt: UInt32 = 0x0000_0080
    /// The sizes of the disks the drive takes.
    static let sizes = [737_280, 1_474_560, 2_949_120]
    private static let cylinders = 80, sides = 2

    // Status register A: interrupt pending, write protect (inverted). B: fixed high bits.
    private var sra: UInt8 = 0
    private var dor: UInt8 = 0
    // Main status: $80 request for master, $40 data direction (1 = to the CPU), low
    // four bits the drives that are seeking.
    private var msr: UInt8 = 0
    private var ccr: UInt8 = 0
    private var status = [UInt8](repeating: 0, count: 3) // ST0–ST2
    private var presentCylinder: UInt8 = 0
    private var impliedSeek = false
    /// True while the control byte gives the SCSI DMA channel to this controller.
    private(set) var hasDMA = false

    // The command being written, its parameters, and the result bytes waiting to be read.
    private var command: UInt8?
    private var parameters: [UInt8] = []
    private var result: [UInt8] = []


    // The drive.
    private var media: Media?
    private var cylinder: UInt8 = 0
    private var head: UInt8 = 0
    private var sector: UInt8 = 0
    private var seekDistance = 0
    private var spinning = false

    // The transfer in progress: what happens when `deadline` comes, the sector buffer
    // (`filled` bytes of `limit`; for a read, `filled` are those still to be delivered)
    // and the sectors still to do.
    private enum Phase { case idle, interrupt, read, write, format }
    private var phase = Phase.idle
    private var buffer = [UInt8](repeating: 0, count: 512)
    private var filled = 0
    private var limit = 0
    private var sectorsLeft = 0
    /// The device time, in microseconds, at which `event` is to be called next.
    private(set) var deadline: UInt64?

    /// True with a disk in the drive.
    var hasMedia: Bool { media != nil }
    // The digital output register's low two bits select a drive; only drive 0 exists.
    private var driveSelected: Bool { dor & 0x03 == 0 }

    /// Puts a disk in the drive, in place of any that is there. It is write-protected
    /// unless the image is open for writing.
    mutating func insert(_ media: Media) throws {
        guard Self.sizes.contains(media.byteCount) else { throw ImageError.size(media.byteCount) }
        self.media = media
        spinning = false
        cylinder = 0; head = 0; sector = 0
        seekDistance = 0
    }

    /// Takes the disk out of the drive.
    mutating func eject() {
        media = nil
        spinning = false
    }

    private var sectorsPerTrack: Int { (media?.byteCount ?? 0) / 512 / Self.sides / Self.cylinders }

    // One sector passes under the head in this many microseconds.
    private var sectorTime: UInt64 {
        switch media?.byteCount {
        case 737_280: 22_000
        case 1_474_560: 11_000
        case 2_949_120: 5_500
        default: 1_000
        }
    }

    // 200 ms from the first cylinder to the last.
    private var seekTime: UInt64 { UInt64(min(seekDistance, Self.cylinders) * 200_000 / Self.cylinders) }

    // MARK: Registers

    /// Reads register `offset` (0–8); 3 and 6 are the board's own.
    mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset {
        case 0: return sra | (driveSelected && media?.isWritable == false ? 0 : 0x02)
        case 1: return 0xC0
        case 2: return dor & 0x0F | (spinning ? 0x10 : 0)
        case 4: return msr
        case 5:
            let value = result.isEmpty ? 0 : result.removeFirst()
            if result.isEmpty {
                msr = msr & ~0x40 | 0x80
                sra &= ~0x80
                interrupts &= ~Self.interrupt
            }
            return value
        case 8:
            // floppy_stat_read: bit 2 says the selected drive is not there. Otherwise the
            // media ID in the low two bits: 0 none, 1 2.88 MiB, 2 1.44 MiB, 3 720 KiB.
            guard driveSelected else { return 0x04 }
            switch media?.byteCount {
            case 737_280: return 3
            case 1_474_560: return 2
            case 2_949_120: return 1
            default: return 0
            }
        default: return 0 // digital input: no disk change line, high density
        }
    }

    /// Writes register `offset` (0–8) at device time `now`.
    mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let changed = dor ^ value
            dor = value
            if changed & 0x04 != 0 {
                if value & 0x04 != 0 { start(now: now, interrupts: &interrupts) } else { stop(interrupts: &interrupts) }
            }
            // Only drive 0 has a motor to turn.
            if changed & 0xF0 != 0 && driveSelected { spinning = value & 0x10 != 0 }
        case 4:
            // Data rate select: bit 7 is a software reset.
            if value & 0x80 != 0 {
                stop(interrupts: &interrupts)
                start(now: now, interrupts: &interrupts)
            }
        case 5: try writeFIFO(value, now: now, interrupts: &interrupts)
        case 7: ccr = value
        case 8:
            hasDMA = value & 0x40 != 0
            if value & 0x20 != 0 { reset(interrupts: &interrupts) }
            if value & 0x80 != 0 && driveSelected { eject() }
        default: break // status registers and the reserved ones
        }
    }

    // floppy_start: leaving reset, ready for a command, and one polling interrupt a
    // second later.
    private mutating func start(now: UInt64, interrupts: inout UInt32) {
        sra &= ~0x80
        msr = msr & ~0x40 | 0x80
        interrupts &= ~Self.interrupt
        phase = .interrupt
        deadline = now + 1_000_000
    }

    private mutating func stop(interrupts: inout UInt32) {
        sra &= ~0x80
        interrupts &= ~Self.interrupt
        phase = .idle
        deadline = nil
        command = nil
        parameters.removeAll()
    }

    /// The control byte's reset, and the board's.
    mutating func reset(interrupts: inout UInt32) {
        dor = 0
        status = [0, 0, 0]
        presentCylinder = 0
        stop(interrupts: &interrupts)
    }

    private mutating func raiseInterrupt(interrupts: inout UInt32) {
        msr = msr & ~0x0F | (result.isEmpty ? 0x80 : 0xC0)
        sra |= 0x80
        interrupts |= Self.interrupt
    }

    private mutating func writeFIFO(_ value: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        msr |= 0x80
        if command == nil {
            command = value
            parameters.removeAll(keepingCapacity: true)
        } else {
            parameters.append(value)
        }
        guard let command else { return }
        let parameterCount: Int = switch command & 0x1F {
        case 0x03, 0x0F: 2 // SPECIFY, SEEK
        case 0x04, 0x07, 0x0A, 0x12: 1 // SENSE DRIVE STATUS, RECALIBRATE, READ ID, PERPENDICULAR
        case 0x13: 3 // CONFIGURE
        case 0x0D: 5 // FORMAT TRACK
        case 0x02, 0x05, 0x06, 0x09, 0x0C, 0x11, 0x16, 0x19, 0x1D: 8 // Transfer commands
        default: 0 // Immediate and invalid commands
        }
        guard parameters.count == parameterCount else { return }
        self.command = nil
        try execute(command, now: now, interrupts: &interrupts)
    }

    // MARK: Commands

    private mutating func execute(_ command: UInt8, now: UInt64, interrupts: inout UInt32) throws {
        switch command & 0x1F {
        case 0x06: transfer(.read, now: now)
        case 0x05: transfer(.write, now: now)
        case 0x0D: // FORMAT TRACK: sector size, sectors per track, gap, fill byte
            guard parameters[0] & 3 == 0 else { return noDrive(now: now) }
            head = parameters[0] >> 2 & 1
            sector = 1
            status = [0, 0, 0]
            checkSectorSize(parameters[1])
            checkDataRate()
            checkProtection()
            if status[0] & 0x40 != 0 {
                setTransferResult()
                phase = .interrupt
            } else {
                filled = 0
                limit = 4
                sectorsLeft = Int(parameters[2])
                phase = .format
                deadline = now + sectorTime
            }
        case 0x0A: // READ ID
            guard parameters[0] & 3 == 0 else { return noDrive(now: now) }
            head = parameters[0] >> 2 & 1
            status = [0, 0, 0]
            checkDataRate()
            setTransferResult()
            phase = .interrupt
            deadline = now + sectorTime
        case 0x07: // RECALIBRATE; a drive that is not there never answers
            guard parameters[0] & 3 == 0 else { return }
            msr |= 0x01
            seek(to: 0)
            presentCylinder = 0
            status = [0x20, 0, 0]
            phase = .interrupt
            deadline = now + seekTime
        case 0x0F: // SEEK; the relative form is not modeled
            guard command & 0x80 == 0 else { throw Unsupported.command(command) }
            status = [0, 0, 0]
            if parameters[0] & 3 == 0 {
                head = parameters[0] >> 2 & 1
                seek(to: parameters[1])
            } else {
                status[0] = 0x20
                seekDistance = 0
            }
            presentCylinder = parameters[1]
            phase = .interrupt
            deadline = now + seekTime
        case 0x08: // SENSE INTERRUPT STATUS
            sra &= ~0x80
            interrupts &= ~Self.interrupt
            result = [status[0], presentCylinder]
            msr |= 0xC0
        case 0x03, 0x12: break // SPECIFY, PERPENDICULAR MODE: timings and gaps of no effect here
        case 0x13: // CONFIGURE: implied seek, polling, write precompensation track
            guard parameters[2] == 0 else { throw Unsupported.pretrack(parameters[2]) }
            impliedSeek = parameters[1] & 0x40 != 0
            if parameters[1] & 0x10 != 0, phase == .interrupt { phase = .idle; deadline = nil }
        case 0x02, 0x04, 0x09, 0x0C, 0x0E, 0x10, 0x11, 0x14, 0x16, 0x19, 0x1D:
            throw Unsupported.command(command)
        default: // invalid command: ST0 $80 a millisecond later
            status[0] = 0x80
            result = [0x80]
            phase = .interrupt
            deadline = now + 1_000
        }
    }

    private mutating func seek(to target: UInt8) {
        status[0] |= 0x20
        seekDistance = abs(Int(target) - Int(cylinder))
        cylinder = target
    }

    private mutating func checkSectorSize(_ code: UInt8) {
        if code != 2 { status[0] |= 0x40; status[1] |= 0x04 }
    }

    // Data rate by capacity: 720 KiB disks are recorded at 250 kbit/s, 1.44 MiB at 500 and
    // 2.88 MiB at 1000.
    private mutating func checkDataRate() {
        let rate: UInt8? = switch media?.byteCount {
        case 737_280: 2
        case 1_474_560: 0
        case 2_949_120: 3
        default: nil
        }
        if rate != ccr & 0x03 { status[0] |= 0x40; status[1] |= 0x04 }
    }

    private mutating func checkProtection() {
        if media?.isWritable != true { status[0] |= 0x40; status[1] |= 0x02 }
    }

    private mutating func setTransferResult() {
        status[0] |= head << 2
        result = [status[0], status[1], status[2], cylinder, head, sector, media == nil ? 0 : 2]
    }

    // A read, write or format on drive 1, 2 or 3: no data.
    private mutating func noDrive(now: UInt64) {
        let drive = parameters[0] & 3, side = parameters[0] >> 2 & 1
        status = [0x40 | side << 2 | drive, 0x04, 0]
        result = [status[0], status[1], 0, 0, side, 0, 0]
        phase = .interrupt
        deadline = now + 1_000
    }

    // READ DATA and WRITE DATA: drive and head, cylinder, head, sector, sector size, last
    // sector of the track, gap, data length.
    private mutating func transfer(_ direction: Phase, now: UInt64) {
        guard parameters[0] & 3 == 0 else { return noDrive(now: now) }
        head = parameters[0] >> 2 & 1
        status = [0, 0, 0]
        if impliedSeek { seek(to: parameters[1]) }
        sector = parameters[3]
        if cylinder != parameters[1] || head != parameters[2] { status[0] |= 0x40; status[2] |= 0x10 }
        checkSectorSize(parameters[4])
        checkDataRate()
        if direction == .write { checkProtection() }
        if status[0] & 0x40 != 0 {
            setTransferResult()
            phase = .interrupt
        } else {
            filled = 0
            limit = 512
            sectorsLeft = Int(parameters[5]) - Int(parameters[3]) + 1
            phase = direction
        }
        deadline = now + seekTime + sectorTime
    }

    // MARK: Transfers

    // Where the sector under the head is in the image, or nil with the error noted.
    private mutating func sectorOffset() -> Int? {
        let perTrack = sectorsPerTrack
        if Int(sector) > perTrack { status[0] |= 0x40; status[1] |= 0x80 }
        if Int(cylinder) >= Self.cylinders { status[0] |= 0x40; status[1] |= 0x04 }
        guard status[0] & 0x40 == 0, sector > 0 else {
            status[0] |= 0x40
            return nil
        }
        return ((Int(cylinder) * Self.sides + Int(head)) * perTrack + Int(sector) - 1) * 512
    }

    // The transfer ends here: the last sector was done, or one could not be.
    private mutating func finishSector(done: Bool) {
        if done {
            sector += 1
            sectorsLeft -= 1
            guard sectorsLeft == 0 else { return }
            // The controller reports the end of a transfer as "end of cylinder".
            if phase != .format { status[0] = 0x40; status[1] |= 0x80 }
        } else {
            sectorsLeft = 0
        }
        setTransferResult()
    }

    /// What is due at `deadline`: the next step of a transfer, or its closing interrupt
    /// as the controller sequences a transfer.
    mutating func event(now: UInt64, dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) throws {
        deadline = nil
        func finish(_ floppy: inout Floppy, interrupts: inout UInt32) {
            floppy.raiseInterrupt(interrupts: &interrupts)
            floppy.phase = .idle
        }
        // The DMA channel took or gave nothing: overrun.
        func starved(_ floppy: inout Floppy, interrupts: inout UInt32) {
            floppy.sectorsLeft = 0
            floppy.status[0] |= 0x40
            floppy.status[1] |= 0x10
            floppy.setTransferResult()
            finish(&floppy, interrupts: &interrupts)
        }
        switch phase {
        case .idle: return
        case .interrupt: return finish(&self, interrupts: &interrupts)
        case .read:
            if filled == 0 && sectorsLeft > 0 {
                if let offset = sectorOffset(), let data = media?.read(offset..<offset + 512) {
                    buffer = Array(data)
                    filled = 512
                    limit = 512
                    finishSector(done: true)
                } else {
                    finishSector(done: false)
                    return finish(&self, interrupts: &interrupts)
                }
            }
            if filled > 0 {
                let before = filled
                if hasDMA {
                    try dma.floppyToMemory(nextByte: {
                        guard filled > 0 else { return nil }
                        filled -= 1
                        return buffer[limit - filled - 1]
                    }, ram: &ram, interrupts: &interrupts)
                }
                if filled == before { return starved(&self, interrupts: &interrupts) }
            }
            if filled == 0 && sectorsLeft == 0 { return finish(&self, interrupts: &interrupts) }
        case .write, .format:
            if filled == limit {
                var done = false
                if phase == .format {
                    // Each sector's ID is cylinder, head, sector,
                    // size. A sector is erased.
                    if buffer[0] == cylinder, buffer[1] == head, buffer[2] == sector, buffer[3] == 2,
                       let offset = sectorOffset() {
                        done = media?.write([UInt8](repeating: 0, count: 512), at: offset) ?? false
                    }
                } else if let offset = sectorOffset() {
                    done = media?.write(Array(buffer[0..<512]), at: offset) ?? false
                }
                filled = 0
                finishSector(done: done)
                if sectorsLeft == 0 { return finish(&self, interrupts: &interrupts) }
            } else {
                let before = filled
                if hasDMA {
                    try dma.floppyFromMemory(accept: {
                        guard filled < limit else { return false }
                        buffer[filled] = $0
                        filled += 1
                        return true
                    }, ram: ram, interrupts: &interrupts)
                }
                if filled == before { return starved(&self, interrupts: &interrupts) }
            }
        }
        deadline = now + sectorTime
    }
}
