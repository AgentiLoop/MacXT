// A channel's control and status register, which is two registers at one address: what the guest
// reads is the channel's condition, what it writes is a set of orders. The bits are those of
// NetBSD's dev/nextdmareg.h, which carries NeXT's nextdev/dma.h. CLEANROOM_SPEC.md, 3.2.

/// The register as read.
struct ControlStatus: OptionSet {
    let rawValue: UInt32

    static let enabled = ControlStatus(rawValue: 0x0100_0000)
    /// Single update: a second buffer waits in start and stop.
    static let chained = ControlStatus(rawValue: 0x0200_0000)
    static let toMemory = ControlStatus(rawValue: 0x0400_0000)
    static let complete = ControlStatus(rawValue: 0x0800_0000)
    static let busFault = ControlStatus(rawValue: 0x1000_0000)

    /// Carries out one write, in the order RESET, SETSUPDATE, SETENABLE, CLRCOMPLETE.
    mutating func obey(_ orders: Orders) {
        if orders.contains(.reset) { subtract([.enabled, .chained, .complete, .busFault]) }
        if orders.contains(.chain) { insert(.chained) }
        if orders.contains(.enable) { insert(.enabled) }
        // "Clear complete conditional": only a running channel, or one this write starts, lets go
        // of COMPLETE. NeXT's dma_intr writes CLRCOMPLETE and then looks for a channel that
        // stopped with COMPLETE still set.
        if orders.contains(.clearComplete), contains(.enabled) { remove(.complete) }
        // Every write settles the direction: there is no bit for "from memory".
        if orders.contains(.toMemory) { insert(.toMemory) } else { remove(.toMemory) }
    }
}

/// The register as written.
struct Orders: OptionSet {
    let rawValue: UInt32

    static let enable = Orders(rawValue: 0x0001_0000)
    static let chain = Orders(rawValue: 0x0002_0000)
    static let toMemory = Orders(rawValue: 0x0004_0000)
    static let clearComplete = Orders(rawValue: 0x0008_0000)
    static let reset = Orders(rawValue: 0x0010_0000)

    /// INITBUF, which the two chips have at different bits.
    static func emptyLine(turbo: Bool) -> Orders { Orders(rawValue: turbo ? 0x0080_0000 : 0x0020_0000) }
}
