// The NeXTcube's optical disk drive, a Canon OMD-1, as the storage processor meets it: words of
// 16 bits go to it as orders, and words of 16 bits come back. From CLEANROOM_SPEC.md, 3.5.
// Manual: none held. What the orders mean comes from the code of NeXT's ROM and kernel that
//   gives them, and the disk's measures from /etc/disktab; times are MacXT's own.

import EmulatorMedia

/// The drive and the disk in it. Nothing here counts time: a drive at work knows when it will be
/// done, and where its head is follows from the time it is asked for.
public struct OpticalDrive {
    // The disk, by the entry "Canon OMD-1" of /etc/disktab.
    public static let blockBytes = 1024, blocksPerTrack = 16
    public static let blockCount = 1029 * 15 * blocksPerTrack
    /// An image holds the blocks the kernel numbers, in order. The first of them is in this track.
    public static let imageBytes = blockCount * blockBytes
    static let firstTrack = 4149

    /// Microseconds. The disk turns 3000 times a minute (NeXT's brochure, "What the future has in storage").
    enum Time {
        static let block: UInt64 = 1250, turn = block * UInt64(OpticalDrive.blocksPerTrack)
        static let order: UInt64 = 20, head: UInt64 = 1_000, home: UInt64 = 100_000
        static let spinUp: UInt64 = 2_000_000, eject: UInt64 = 1_000_000
        /// The head sets off and settles as when it is made ready, and crosses two tracks in 37: a third of
        /// the way over the disk takes 96 ms, the published average (BYTE, November 1988; ACM, doi 10.1145/74657.74659).
        static func seek(over tracks: Int) -> UInt64 { tracks == 0 ? order : head + UInt64(tracks) * 37 / 2 }
    }

    /// The first status word.
    struct Status: OptionSet {
        let rawValue: UInt16
        static let loaded = Status(rawValue: 1 << 2), unknownOrder = Status(rawValue: 1 << 5)
        static let still = Status(rawValue: 1 << 9), locked = Status(rawValue: 1 << 13), empty = Status(rawValue: 1 << 14)
    }

    enum Order: Equatable {
        case seek(Int), highTrack(Int), home
        case status, track, moreStatus, versions, forgetStatus
        /// The head is made ready to read or verify, or to write or erase.
        case prepare(changes: Bool)
        case spin(Bool), eject, follow(Bool)
        case unknown

        init(_ word: UInt16) {
            switch word {
            case 0x0000...0x0FFF: self = .seek(Int(word))
            case 0xA000...0xA00F: self = .highTrack(Int(word & 15) << 12)
            case 0x1000: self = .home
            case 0x2000: self = .status
            case 0x2200: self = .track
            case 0x2800, 0x2A00: self = .moreStatus
            case 0x3F00: self = .versions
            case 0x4100, 0x4200: self = .prepare(changes: false)
            case 0x4300, 0x4400: self = .prepare(changes: true)
            case 0x5000: self = .forgetStatus
            case 0x5200: self = .spin(false)
            case 0x5300: self = .spin(true)
            case 0x5600: self = .eject
            case 0x5900: self = .follow(true)
            case 0x5A00: self = .follow(false)
            default: self = .unknown
            }
        }

        /// Of no use without a disk.
        var needsDisk: Bool {
            switch self {
            case .seek, .home, .prepare, .spin(true): return true
            default: return false
            }
        }
    }

    /// Where the head is. The track is a spiral: a head that follows it is a track further on
    /// after each turn. It goes on following, or not, wherever it is sent: the kernel sends it to
    /// the track before the one it wants, and lets the spiral take it there.
    private struct Head {
        var track = 0, turn: UInt64 = 0, follows = false

        func track(at time: UInt64) -> Int { follows ? track + Int(time / Time.turn - turn) : track }
        mutating func put(on newTrack: Int, at time: UInt64) { (track, turn) = (newTrack, time / Time.turn) }
    }

    public private(set) var disk: Media?
    private var turning = false
    /// When the disk just put in will be up to speed.
    private var loadedAt: UInt64?
    private var head = Head()
    private var highTrack = 0

    /// The order being carried out.
    private var order: (what: Order, doneAt: UInt64)?
    /// The word the last order asked for, until it is fetched.
    private var answer: UInt16?
    private var status: Status = []
    /// Something happened that the computer should look into.
    private(set) var attention = false

    /// It takes no order while it carries one out or has a word to be fetched.
    var takesOrders: Bool { order == nil && answer == nil }
    var isBusy: Bool { order != nil }
    private var isLoaded: Bool { disk != nil && loadedAt == nil }

    /// When something in it is next to happen.
    var nextEvent: UInt64? { [order?.doneAt, loadedAt].compactMap { $0 }.min() }

    // MARK: The disk

    /// Puts a disk in, which starts turning by itself; nil takes it out by force.
    mutating func insert(_ newDisk: Media?, now: UInt64) {
        (disk, turning) = (newDisk, false)
        loadedAt = newDisk == nil ? nil : now + Time.spinUp
    }

    /// The machine is switched on again. The disk stays in, at rest.
    mutating func restart() {
        let disk = disk
        self = OpticalDrive()
        self.disk = disk
    }

    /// The storage processor's reset line. The disk goes on turning.
    mutating func reset(now: UInt64) {
        head.put(on: head.track(at: now), at: now)
        head.follows = false
        (order, answer, status, attention) = (nil, nil, [], false)
    }

    // MARK: Orders

    mutating func take(_ word: UInt16, now: UInt64) {
        guard takesOrders else { return }
        let what = Order(word)
        order = (what, now + duration(of: what, now))
    }

    mutating func fetchAnswer() -> UInt16? {
        defer { answer = nil }
        return answer
    }

    private func duration(of what: Order, _ now: UInt64) -> UInt64 {
        switch what {
        case let .seek(low): return Time.seek(over: abs(highTrack + low - head.track(at: now)))
        case .home: return Time.home
        case .prepare: return Time.head
        case .spin(true) where isLoaded && !turning: return Time.spinUp
        case .spin(true): return max(Time.order, loadedAt.map { $0 - min($0, now) } ?? 0)
        case .eject where disk != nil: return Time.eject
        default: return Time.order
        }
    }

    /// Does what is due by `now`. Answers when the order being carried out ended, if it did.
    mutating func pass(now: UInt64) -> UInt64? {
        if let time = loadedAt, time <= now {
            (loadedAt, turning) = (nil, true)
            call(.loaded)
        }
        guard let (what, time) = order, time <= now else { return nil }
        order = nil
        carryOut(what, at: time)
        return time
    }

    private mutating func call(_ reason: Status) {
        status.insert(reason)
        attention = true
    }

    private mutating func carryOut(_ what: Order, at time: UInt64) {
        // It is by this that the kernel learns that there is no disk.
        if what.needsDisk, !isLoaded { attention = true }
        switch what {
        case let .seek(low): head.put(on: highTrack + low, at: time)
        case .home: head.put(on: 0, at: time)
        case let .highTrack(high): highTrack = high
        case .status: answer = status.union(isLoaded ? [] : .empty).union(turning ? [] : .still).rawValue
        case .track: answer = UInt16(truncatingIfNeeded: head.track(at: time))
        case .moreStatus: answer = 0
        case .versions: answer = 0x0110
        case .forgetStatus: (status, attention) = ([], false)
        case let .prepare(changes): if changes, disk?.isWritable == false { call(.locked) }
        case let .spin(on): turning = on && isLoaded
        case .eject: (disk, loadedAt, turning) = (nil, nil, false)
        case let .follow(on):
            head.put(on: head.track(at: time), at: time)
            head.follows = on
        case .unknown: call(.unknownOrder)
        }
    }

    // MARK: The blocks

    /// When a block next begins to pass under the head; nil if it does not come there.
    func arrival(track: Int, block: Int, after time: UInt64) -> UInt64? {
        let ahead = track - head.track(at: time)
        guard turning, ahead == 0 || head.follows && ahead > 0 else { return nil }
        let begins = (time / Time.turn + UInt64(ahead)) * Time.turn + UInt64(block) * Time.block
        if begins >= time { return begins }
        return head.follows ? nil : begins + Time.turn      // gone by, and the head goes on
    }

    /// The disk has tracks before and after those of the image. They are blank and stay so.
    private static func place(_ track: Int, _ block: Int) -> Int? {
        let number = (track - firstTrack) * blocksPerTrack + block
        return (0..<blockCount).contains(number) ? number * blockBytes : nil
    }

    /// nil when it cannot be read. An image that is too short ends in blank blocks.
    func read(track: Int, block: Int) -> [UInt8]? {
        guard let disk else { return nil }
        guard let start = Self.place(track, block), start < disk.byteCount else { return [UInt8](repeating: 0, count: Self.blockBytes) }
        return disk.read(start..<start + Self.blockBytes).map { [UInt8]($0) }
    }

    func write(_ bytes: [UInt8], track: Int, block: Int) -> Bool {
        guard let disk, disk.isWritable else { return false }
        return Self.place(track, block).map { disk.write(bytes, at: $0) } ?? true
    }
}
