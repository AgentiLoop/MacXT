// The storage processor and the disk: blocks that go by under the head and are read, written,
// erased or looked at. From CLEANROOM_SPEC.md, 3.6.
// Manual: none held; see Optical.swift.

/// A command under way: some blocks, one after the other, as they come.
struct DiskPass {
    enum Work: UInt8 { case write = 1, read = 2, erase = 4, verify = 8 }

    enum Phase {
        /// The drive is still seeking.
        case waiting
        /// The block will have gone by at `until`.
        case approaching(until: UInt64)
        /// It does not come; the search is given up at `until`.
        case searching(until: UInt64)
        /// Between the disk and memory. By `until` the next block has gone by, and it is too late.
        /// Until `resumes` the processor holds its hand: the channel's interrupt says that a
        /// buffer is full, and the kernel gives it the one after next.
        case moving(bytes: [UInt8], went: UInt64, resumes: UInt64, until: UInt64)
    }

    let work: Work
    var track: Int, block: Int
    var left: Int
    /// From one block to the next.
    let step: Int
    var phase = Phase.waiting

    var nextEvent: UInt64? {
        switch phase {
        case .waiting: return nil
        case let .approaching(until), let .searching(until): return until
        case let .moving(_, _, resumes, until): return min(resumes, until)
        }
    }

    mutating func goOn() {
        let next = block + step
        (track, block) = (track + next / OpticalDrive.blocksPerTrack, next % OpticalDrive.blocksPerTrack)
        left -= 1
    }
}

extension OpticalController {
    private static let patience = 4 * OpticalDrive.Time.turn

    /// The lower half of register 7, with the registers that say which blocks.
    mutating func beginPass(_ command: UInt8, now: UInt64) {
        pass = nil
        guard drive != nil, let work = DiskPass.Work(rawValue: command & 0x0F) else { return }
        (registers[Self.fault], registers[Self.corrected]) = (0, 0)
        pass = DiskPass(work: work, track: Int(registers[0]) << 8 | Int(registers[1]), block: Int(registers[2] & 15),
                        left: registers[Self.count] == 0 ? 256 : Int(registers[Self.count]), step: Int(registers[2] >> 4))
        if drive?.isBusy == false { approach(after: now) }
    }

    /// Waits for the block that is next, from `time` on.
    mutating func approach(after time: UInt64) {
        guard let next = pass else { return }
        let begins = isDriveChosen ? drive?.arrival(track: next.track, block: next.block, after: time) : nil
        if let begins, begins - time < Self.patience {
            pass?.phase = .approaching(until: begins + OpticalDrive.Time.block)
        } else {
            pass?.phase = .searching(until: time + Self.patience)
        }
    }

    /// Does what is due by `now`.
    mutating func servePass<DMA: OpticalDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) {
        // Each turn ends a phase or, when a block waits for its channel, the loop.
        while let current = pass {
            switch current.phase {
            case .waiting: return
            case let .searching(until):
                guard until <= now else { return }
                return endPass(Self.notFound)
            case let .approaching(until):
                guard until <= now else { return }
                begin(current, gone: until)
            case .moving:
                guard move(now, &dma, &ram, &interrupts) else { return }
            }
        }
    }

    /// The block has gone by.
    private mutating func begin(_ current: DiskPass, gone: UInt64) {
        func moving(_ bytes: [UInt8]) -> DiskPass.Phase {
            .moving(bytes: bytes, went: gone, resumes: gone, until: gone + OpticalDrive.Time.block)
        }
        switch current.work {
        case .read:
            guard let bytes = drive?.read(track: current.track, block: current.block) else { return endPass(Self.unreadable) }
            pass?.phase = moving(bytes)
        case .write: pass?.phase = moving([])
        case .erase: record([UInt8](repeating: 0, count: OpticalDrive.blockBytes), gone: gone)
        case .verify: finishBlock(gone: gone)
        }
    }

    /// Moves what the channel takes or gives. True if there may be more to do at once.
    private mutating func move<DMA: OpticalDMA>(_ now: UInt64, _ dma: inout DMA, _ ram: inout [UInt8], _ interrupts: inout UInt32) -> Bool {
        guard let work = pass?.work, case .moving(var bytes, let gone, let resumes, let until) = pass?.phase else { return false }
        guard until > now else {
            registers[Self.fault] = Self.starved
            endPass(Self.failed)
            return false
        }
        guard resumes <= now else { return false }
        let moved: Int, isDone: Bool
        if work == .read {
            moved = dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts)
            bytes.removeFirst(moved)
            isDone = bytes.isEmpty
        } else {
            let before = bytes.count
            bytes += dma.opticalBytes(OpticalDrive.blockBytes - before, ram: ram, interrupts: &interrupts)
            moved = bytes.count - before
            isDone = bytes.count == OpticalDrive.blockBytes
        }
        guard isDone else {
            // With nothing moved, the channel's registers say when to try again (`channelChanged`).
            let pause = moved == 0 ? until : now + OpticalDrive.Time.block * UInt64(moved) / UInt64(OpticalDrive.blockBytes)
            pass?.phase = .moving(bytes: bytes, went: gone, resumes: pause, until: until)
            return false
        }
        if work == .read { finishBlock(gone: gone) } else { record(bytes, gone: gone) }
        return true
    }

    /// The channel was given something: a block that waits for it need not wait longer.
    mutating func resumeMove(now: UInt64) {
        guard case .moving(let bytes, let gone, let resumes, let until) = pass?.phase, resumes == until else { return }
        pass?.phase = .moving(bytes: bytes, went: gone, resumes: now, until: until)
    }

    private mutating func record(_ bytes: [UInt8], gone: UInt64) {
        guard let current = pass, drive?.write(bytes, track: current.track, block: current.block) == true else { return endPass(Self.unreadable) }
        finishBlock(gone: gone)
    }

    private mutating func finishBlock(gone: UInt64) {
        pass?.goOn()
        guard let current = pass, current.left > 0 else {
            return endPass(Self.passDone | (pass?.work == .read || pass?.work == .verify ? Self.done : 0))
        }
        approach(after: gone)
    }

    private mutating func endPass(_ bits: UInt8) {
        registers[Self.count] = UInt8(truncatingIfNeeded: pass?.left ?? 0)
        pass = nil
        registers[Self.command] = 0
        registers[Self.status] |= bits
    }
}
