// Where the chip's seconds come from: MacXT's own, no part of the chip. CLEANROOM_II.md, 4.7.

import Foundation

/// The Mac's clock, or a time that was set. A machine that runs ahead of the Mac sees its own
/// seconds pass between two readings (the ROM times the clock against the processor), and is
/// brought back to the Mac's time after a few of them.
enum TimeSource {
    /// The Mac's, never read yet.
    case host
    /// The Mac's, read at `start`, and the machine's seconds since.
    case following(start: Int, ticks: Int)
    case fixed(Int)

    static let followTicks = 8

    private static var hostNow: Int { Int(Date().timeIntervalSince1970) }

    var seconds: Int {
        switch self {
        case let .fixed(seconds): return seconds
        case let .following(start, ticks) where ticks < Self.followTicks: return max(Self.hostNow, start + ticks)
        case .following, .host: return Self.hostNow
        }
    }

    mutating func advanceSecond() {
        switch self {
        case let .fixed(seconds): self = .fixed(seconds + 1)
        case let .following(start, ticks): self = .following(start: start, ticks: ticks + 1)
        case .host: break
        }
    }

    /// The seconds for the chip, which starts to follow the Mac's clock from here if it did not or
    /// has done so for long enough.
    mutating func read() -> Int {
        switch self {
        case .host: self = .following(start: Self.hostNow, ticks: 0)
        case let .following(_, ticks) where ticks >= Self.followTicks: self = .following(start: Self.hostNow, ticks: 0)
        case .following, .fixed: break
        }
        return seconds
    }
}
