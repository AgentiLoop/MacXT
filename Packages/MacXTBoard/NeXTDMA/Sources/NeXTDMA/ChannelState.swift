// What one channel remembers. struct dma_dev has eight address registers in a row; they are four
// pairs, and each pair is a stretch of memory: where to go on, and where to stop.
// CLEANROOM_SPEC.md, 3.1 and 3.3.

/// A stretch of memory still to be moved.
struct Leg {
    var next: UInt32 = 0
    var limit: UInt32 = 0

    var isFinished: Bool { next == limit }
    /// The bytes left; none if the limit lies behind.
    var length: Int { limit > next ? Int(limit - next) : 0 }
    /// The bytes left of the quad longword next lies in, or of the leg if that ends sooner.
    var lineLength: Int { min(16 - Int(next & 15), Int(limit &- next)) }
    /// NeXT's rule for a SCSI buffer: it begins on a long and ends on a quad longword.
    var suitsSCSI: Bool { next & 3 == 0 && limit & 15 == 0 }
    var liesOnLines: Bool { (next | limit) & 15 == 0 }

    mutating func advance(_ count: Int) { next += UInt32(count) }
}

struct ChannelState {
    var status: ControlStatus = []
    /// Next and limit: the buffer being moved.
    var leg = Leg()
    /// Start and stop: the buffer to go on with, if the channel is chained.
    var following = Leg()
    var savedLeg = Leg()
    var savedFollowing = Leg()

    var isEnabled: Bool { status.contains(.enabled) }
    /// Enabled with bytes left to move.
    var hasWork: Bool { status.contains(.enabled) && leg.next < leg.limit }

    /// The buffer is done. A chained channel goes on with the following leg, complete and still
    /// enabled; any other stops. NeXT's dma_intr tells the two apart by just that.
    mutating func finishLeg() {
        status.insert(.complete)
        if status.remove(.chained) != nil { leg = following } else { status.remove(.enabled) }
    }

    /// The channel was sent outside main memory: it stops where it is.
    mutating func fault() {
        status.remove(.enabled)
        status.formUnion([.complete, .busFault])
    }

    /// The registers as the guest addresses them. The CSR is only read here: writing it is an
    /// order, not a store.
    func value(of register: DMAController.Register) -> UInt32 {
        switch register {
        case .csr: return status.rawValue
        case .nextInitbuf: return leg.next
        case let .current(pointer): return Self.pick(pointer, leg, following)
        case let .saved(pointer): return Self.pick(pointer, savedLeg, savedFollowing)
        }
    }

    mutating func point(_ pointer: DMAController.Pointer, at address: UInt32) {
        Self.place(address, pointer, &leg, &following)
    }

    mutating func save(_ pointer: DMAController.Pointer, _ address: UInt32) {
        Self.place(address, pointer, &savedLeg, &savedFollowing)
    }

    private static func pick(_ pointer: DMAController.Pointer, _ leg: Leg, _ following: Leg) -> UInt32 {
        switch pointer {
        case .next: return leg.next
        case .limit: return leg.limit
        case .start: return following.next
        case .stop: return following.limit
        }
    }

    private static func place(_ address: UInt32, _ pointer: DMAController.Pointer, _ leg: inout Leg, _ following: inout Leg) {
        switch pointer {
        case .next: leg.next = address
        case .limit: leg.limit = address
        case .start: following.next = address
        case .stop: following.limit = address
        }
    }
}
