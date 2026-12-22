// What travels up the line from the monitor: words of 32 bits, from the keyboard at address 0,
// the mouse at address 1, or the monitor itself. CLEANROOM_SPEC.md, 3.3 and 3.4.

struct MonitorWord: Equatable {
    var bits: UInt32 = 0

    enum Sender { case keyboard, mouse, other }

    private static let fromKeyboard: UInt32 = 0x1000_0000
    private static let fromMouse: UInt32 = 0x0100_0000
    private static let valid: UInt32 = 0x0000_8000
    private static let released: UInt32 = 0x0000_0080

    /// Bit 30 makes the ROM and the kernel pass the word over. With bit 28 clear as well they
    /// would take it for a keyboard plugged in again, and give it its address anew.
    static let nothingAnswered = MonitorWord(bits: 0x5000_0000)

    static func revision(_ revision: UInt8) -> MonitorWord { MonitorWord(bits: UInt32(revision) << 16) }

    static func key(_ code: UInt8, held: UInt8, down: Bool) -> MonitorWord {
        MonitorWord(bits: fromKeyboard | valid | UInt32(held & 0x7F) << 8 | (down ? 0 : released) | UInt32(code & 0x7F))
    }

    /// Each of the two low bytes has a button in bit 0, set while it is up, and above it seven
    /// bits of movement, which the kernel subtracts.
    static func mouse(dx: Int, dy: Int, left: Bool, right: Bool) -> MonitorWord {
        func half(_ movement: Int, _ pressed: Bool) -> UInt32 {
            let subtracted = -max(-63, min(64, movement))
            return UInt32(subtracted & 0x7F) << 1 | (pressed ? 0 : 1)
        }
        return MonitorWord(bits: fromMouse | half(dy, right) << 8 | half(dx, left))
    }

    /// Whose word the guest takes this for.
    var sender: Sender {
        if bits & 0x4F00_0000 == Self.fromMouse { return .mouse }
        return bits & 0x5F00_8000 == Self.fromKeyboard | Self.valid ? .keyboard : .other
    }

    /// The combinations the interface acts on by itself (NeXT's documentation; the kernel's nmi
    /// and km_reset).
    enum Chord { case reset, interrupt }

    var chord: Chord? {
        guard bits & 0xF000_0000 == Self.fromKeyboard, bits & (Self.valid | Self.released) == Self.valid else { return nil }
        let held = Modifiers(rawValue: UInt8(truncatingIfNeeded: bits >> 8 & 0x7F))
        switch bits & 0x7F {
        // Command-Alternate-*, the two keys at the lower left.
        case 0x25 where held.isSuperset(of: [.leftCommand, .leftAlternate]): return .reset
        // The ~ key with the right Command key. The NMI's routine reads the word to see whether
        // the left one is held as well.
        case 0x26 where held.contains(.rightCommand): return .interrupt
        default: return nil
        }
    }

    struct Modifiers: OptionSet {
        let rawValue: UInt8
        static let leftCommand = Modifiers(rawValue: 0x08)
        static let rightCommand = Modifiers(rawValue: 0x10)
        static let leftAlternate = Modifiers(rawValue: 0x20)
    }
}

/// The addresses the monitor asks for data. The guest names one in each of a word's upper seven
/// nibbles, $F for none; the last nibble is not an address.
struct PollList {
    private var asked: UInt16

    init(_ word: UInt32) {
        asked = stride(from: 4, through: 28, by: 4).reduce(0) { $0 | 1 << (word >> UInt32($1) & 15) }
    }

    /// As after a reset: a word of zeros, which asks the keyboard seven times.
    static let cleared = PollList(0)

    func asks(_ address: Int) -> Bool { asked >> address & 1 != 0 }
}
