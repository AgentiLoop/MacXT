// Manual: none held: no NeXT or Canon manual for the optical storage processor is held by the
//   project. What is here is what the NeXTcube's ROM asks of the chip in its power-on test
//   (NeXT's "System Test Error Codes", MO Drive ECC Tests, codes 81-86) and what the ROMs and
//   the kernels write to it, with and without a drive. The measurements are in this package's
//   CLEANROOM_SPEC.md, "Evidence".

import EmulatorMedia
import OpticalECC

/// The optical channel of the DMA controller, as the chip's block store uses it.
public protocol OpticalDMA {
    /// Up to `count` bytes from main memory, in order; fewer, or none, when the channel is not
    /// enabled or has no more to give.
    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8]
    /// Puts bytes into main memory, in order, and answers how many the channel took.
    mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int
}

/// The optical storage processor of a NeXT CPU board: 23 byte registers and a store for one
/// block, which it fills from memory or empties to memory through the optical DMA channel,
/// adding the block's check bytes on the way out or using them to put the block right on the way
/// in. With a drive it also gives that its orders (OpticalDrive.swift) and moves blocks between
/// the disk and memory (DiskPass.swift).
public struct OpticalController {
    public static let registerCount = 23
    /// Register 4: a 1 in bit 3 says the last command is done; writing a 1 to a bit clears it.
    static let status = 4, done: UInt8 = 0x08
    /// Its other bits need a drive: bits 0 and 1 are the drive's own, that it takes orders and that
    /// it wants to be looked after; the others say how a pass over the disk ended.
    static let takesOrders: UInt8 = 0x01, attention: UInt8 = 0x02
    static let passDone: UInt8 = 0x04, notFound: UInt8 = 0x10, unreadable: UInt8 = 0x20, failed: UInt8 = 0x80
    /// Register 3: blocks still to go, 0 for 256. Register 5: which bits of the status interrupt.
    static let count = 3, mask = 5
    /// Register 6: bit 6 keeps a block between memory and the store (the only way a block can
    /// go with no drive); bit 5 says that memory's side of it is the block with its check bytes.
    static let mode = 6, storeOnly: UInt8 = 0x40, checkedInMemory: UInt8 = 0x20
    /// Register 7: bit 6 fills the store from memory, bit 7 empties it to memory, bit 5 fetches the
    /// drive's answer, and the lower half is a pass over the disk.
    static let command = 7, fill: UInt8 = 0x40, empty: UInt8 = 0x80, fetch: UInt8 = 0x20
    /// Registers 8 and 9: a word to the drive, sent by writing the second, or its answer.
    static let word = 8
    /// Register 10: why a pass failed; bit 3, that memory was not in time.
    static let fault = 10, starved: UInt8 = 0x08
    /// Register 11: how many bytes the last block put right had wrong.
    static let corrected = 11

    private enum Work { case none, filling, emptying }

    var registers = [UInt8](repeating: 0, count: registerCount)
    /// The block in the store, without check bytes.
    private var block = [UInt8](repeating: 0, count: OpticalBlockCode.plainByteCount)
    /// The bytes on their way: gathered so far when filling, all to go out when emptying.
    private var passing: [UInt8] = []
    private var wanted = 0
    private var stored = 0
    private var work = Work.none
    /// A command is waiting and something it waits for may have changed.
    public private(set) var wantsService = false

    var drive: OpticalDrive?
    var pass: DiskPass?
    private var answer: UInt16 = 0
    /// When `service` is next to be called for the drive's or the disk's sake.
    public private(set) var deadline: UInt64?

    /// The drive is there or not for good, as the machine is built.
    public init(drive hasDrive: Bool = false) { drive = hasDrive ? OpticalDrive() : nil }

    /// The register an address names: 0 to 22 at $02012000.
    public static func register(_ address: UInt32) -> Int? {
        let offset = address &- 0x0201_2000
        return offset < UInt32(registerCount) ? Int(offset) : nil
    }

    /// A disk that is in the drive stays there.
    public mutating func reset() {
        var drive = drive
        drive?.restart()
        self = Self()
        self.drive = drive
    }

    // MARK: The drive

    /// The kernel looks for two drives; there is only the first.
    var isDriveChosen: Bool { registers[Self.mode] & 3 == 0 }

    /// nil without a drive.
    public var hasDisk: Bool? { drive.map { $0.disk != nil } }

    /// nil takes the disk out by force: properly it is the guest that ejects it.
    public mutating func insert(_ disk: Media?, now: UInt64) {
        drive?.insert(disk, now: now)
        plan()
    }

    private mutating func plan() {
        guard let drive else { return }     // nothing here has a time of its own
        deadline = [drive.nextEvent, pass?.nextEvent].compactMap { $0 }.min()
    }

    private var currentStatus: UInt8 {
        guard let drive, isDriveChosen else { return registers[Self.status] }
        return registers[Self.status] | (drive.takesOrders ? Self.takesOrders : 0) | (drive.attention ? Self.attention : 0)
    }

    /// The processor's own interrupt; nil without a drive, when nobody has seen one.
    public var interrupts: Bool? { drive == nil ? nil : currentStatus & registers[Self.mask] != 0 }

    // MARK: Registers

    public func readByte(_ register: Int) -> UInt8 {
        guard drive != nil else { return registers[register] }
        switch register {
        case Self.status: return currentStatus
        case Self.count: return pass.map { UInt8(truncatingIfNeeded: $0.left) } ?? registers[register]
        case Self.word: return UInt8(answer >> 8)
        case Self.word + 1: return UInt8(answer & 0xFF)
        default: return registers[register]
        }
    }

    /// `now` is the board's time in microseconds, as in `service`; it matters to a drive only.
    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64 = 0) {
        switch register {
        case Self.status:
            registers[Self.status] &= ~value
            if value & Self.takesOrders != 0, drive != nil {
                pass = nil
                drive?.reset(now: now)
            }
        case Self.command:
            registers[Self.command] = value
            begin(value)
            if value & Self.fetch != 0, isDriveChosen, let word = drive?.fetchAnswer() { answer = word }
            beginPass(value, now: now)
        default:
            registers[register] = value
            if register == Self.word + 1, isDriveChosen { drive?.take(UInt16(registers[Self.word]) << 8 | UInt16(value), now: now) }
        }
        plan()
    }

    private mutating func begin(_ command: UInt8) {
        let checked = registers[Self.mode] & Self.checkedInMemory != 0
        work = .none
        if registers[Self.mode] & Self.storeOnly != 0 {
            if command & Self.fill != 0 {
                work = .filling
                passing = []
                wanted = checked ? OpticalBlockCode.checkedByteCount : OpticalBlockCode.plainByteCount
            } else if command & Self.empty != 0 {
                work = .emptying
                passing = checked ? block : OpticalBlockCode.addingCheckBytes(to: block)
                stored = 0
            }
        }
        wantsService = work != .none
    }

    /// Told that a register of the optical DMA channel was written.
    public mutating func channelChanged(now: UInt64 = 0) {
        if work != .none { wantsService = true }
        resumeMove(now: now)
        plan()
    }

    /// Moves what the channel allows of the waiting command's block, and does what is due at the
    /// drive and the disk.
    public mutating func service<DMA: OpticalDMA>(now: UInt64 = 0, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) {
        serveStore(&dma, &ram, &interrupts)
        guard let due = deadline, due <= now else { return }
        if let time = drive?.pass(now: now), pass != nil { approach(after: time) }
        servePass(now: now, dma: &dma, ram: &ram, interrupts: &interrupts)
        plan()
    }

    /// With the whole block moved the command is done.
    private mutating func serveStore<DMA: OpticalDMA>(_ dma: inout DMA, _ ram: inout [UInt8], _ interrupts: inout UInt32) {
        wantsService = false
        switch work {
        case .none: return
        case .filling:
            passing += dma.opticalBytes(wanted - passing.count, ram: ram, interrupts: &interrupts)
            guard passing.count == wanted else { return }
            if wanted == OpticalBlockCode.checkedByteCount {
                let result = OpticalBlockCode.removingCheckBytes(correcting: passing)
                block = result.plainBlock
                registers[Self.corrected] = UInt8(min(result.correctedByteCount, 255))
            } else {
                block = passing
            }
        case .emptying:
            stored += dma.opticalStore(passing[stored...], ram: &ram, interrupts: &interrupts)
            guard stored == passing.count else { return }
        }
        work = .none
        passing = []
        registers[Self.status] |= Self.done
    }
}
