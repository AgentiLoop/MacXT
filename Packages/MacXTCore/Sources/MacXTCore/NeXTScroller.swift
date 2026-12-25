// NeXTSTEP's scrollers as they are in the guest's picture: which one belongs to what is under
// the pointer, where its knob is and where its arrows are.
// Manual: none; read off the screens of NEXTSTEP 3.3 and OPENSTEP 4.2, grey and colour, which
//   draw them dot for dot the same (CLEANROOM_SPEC.md 8.6).

import EmulatorDisplay
import GuestScreen

/// The guest's screen as it was last shown.
struct GuestPicture {
    let bytes: [UInt8]
    let format: PictureFormat
    let screen: ScreenSize
    let rowBytes: Int

    /// Black 0, dark grey 1, light grey 2, white 3, the four NeXTSTEP draws its controls in; nil
    /// for any other colour and outside the screen.
    func level(_ x: Int, _ y: Int) -> UInt8? {
        guard x >= 0, y >= 0, x < screen.width, y < screen.height else { return nil }
        switch format {
        case .gray2:
            return 3 - bytes[y * rowBytes + x / 4] >> (6 - UInt8(x & 3) * 2) & 3
        case .rgb444:
            let at = y * rowBytes + x * 2, red = bytes[at] >> 4
            return red % 5 == 0 && red == bytes[at] & 15 && red == bytes[at + 1] >> 4 ? red / 5 : nil
        case .rgba, .rgbx:
            let at = y * rowBytes + x * 4, red = bytes[at]
            return red % 85 == 0 && red == bytes[at + 1] && red == bytes[at + 2] ? red / 85 : nil
        }
    }

    /// Whether what is around a point, as far as a pointer there reaches, is the same in both.
    func matches(_ other: GuestPicture, around point: (x: Int, y: Int)) -> Bool {
        guard format == other.format, screen == other.screen, rowBytes == other.rowBytes else { return false }
        let left = format.rowBytes(width: max(0, point.x - 16)), right = format.rowBytes(width: min(screen.width, point.x + 16))
        return (max(0, point.y - 16)..<min(screen.height, point.y + 16)).allSatisfy { y in
            let row = y * rowBytes + left..<y * rowBytes + right
            return bytes[row] == other.bytes[row]
        }
    }
}

/// A scroller that has something to scroll: without that NeXTSTEP draws neither arrows nor knob.
struct NeXTScroller: Equatable {
    enum Axis { case vertical, horizontal }

    let axis: Axis
    /// Where along the axis the scroller lies, its arrows included, and across it.
    let span: Range<Int>
    let breadth: Range<Int>
    /// The part of `span` the knob moves in, and the knob.
    let trough: Range<Int>
    let knob: Range<Int>
    /// The middles of the arrows, along the axis: towards the beginning and the end.
    let back: Int, forward: Int

    /// The point `along` the axis, in the middle of the scroller.
    func point(_ along: Int) -> (x: Int, y: Int) {
        let across = (breadth.lowerBound + breadth.upperBound) / 2
        return axis == .vertical ? (across, along) : (along, across)
    }

    /// How far what is shown moves when the knob moves by one: the knob is to the trough as what
    /// is in view, which is about as long as the scroller, is to all there is.
    var reach: Double { Double(span.count) / Double(knob.count) }

    // MARK: Finding one

    /// The scroller of what is at `x`, `y`. NeXTSTEP has them to the left of what they scroll, or
    /// below it.
    static func find(_ axis: Axis, at x: Int, _ y: Int, in picture: GuestPicture) -> NeXTScroller? {
        // Everything below is written for upright ones; a level one is that with x and y exchanged,
        // and has its arrows at the other end.
        let level = { (across: Int, along: Int) in
            axis == .vertical ? picture.level(across, along) : picture.level(along, across)
        }
        let (across, along) = axis == .vertical ? (x, y) : (y, x)
        let (width, length) = axis == .vertical ? (picture.screen.width, picture.screen.height) : (picture.screen.height, picture.screen.width)
        // The nearest one first. Beyond an edge there is another window; `nearer` is the line next to
        // a scroller at `left` on the side of the pointer, behind its frame.
        let places = axis == .vertical ? stride(from: across + 4, to: 3, by: -1) : stride(from: across - 13, to: width, by: 1)
        for left in places {
            if isRim(left, along, level), let found = scroller(axis, left, along, length, level) { return found }
            let nearer = axis == .vertical ? left + 14 : left - 6
            if axis == .vertical ? nearer < across : nearer > across, isEdge(nearer, along, length, level) { return nil }
        }
        return nil
    }

    // The guest's pointer may be on the scroller, above all while the hand is at work there. It is
    // narrower, so one of any two sides is always to be seen.

    private typealias Level = (Int, Int) -> UInt8?

    /// The scroller has a light line along each side, inside its frame. `left` is where the
    /// arrows begin, four in from the first.
    private static func isRim(_ left: Int, _ along: Int, _ level: Level) -> Bool {
        level(left - 4, along) == 2 && level(left - 5, along) != 2 || level(left + 13, along) == 2 && level(left + 14, along) != 2
    }

    /// A black line along the axis that is too long to be part of a letter.
    private static func isEdge(_ across: Int, _ along: Int, _ length: Int, _ level: Level) -> Bool {
        var from = along, to = along
        while from >= 0, along - from < 40, level(across, from) == 0 { from -= 1 }
        while to < length, to - along < 40, level(across, to) == 0 { to += 1 }
        return to - from > 40
    }

    private static func scroller(_ axis: Axis, _ left: Int, _ along: Int, _ length: Int, _ level: Level) -> NeXTScroller? {
        var from = along, to = along + 1
        while from > 0, isRim(left, from - 1, level) { from -= 1 }
        while to < length, isRim(left, to, level) { to += 1 }
        guard to - from > 50 else { return nil }
        // Two arrows of 17 each and a light line, at the bottom or at the left.
        func hasArrows(_ at: Int) -> Bool { isArrow(left, at + 4, false, level) && isArrow(left, at + 21, true, level) }
        var arrows = axis == .vertical ? to - 35 : from
        if !hasArrows(arrows) {
            // An upright scroller put straight at a window's edge, as WebBrowser's is, has that edge for its rim, and the
            // edge goes on past both its ends. Its arrows are somewhere along it, not above where the pointer is, and it
            // reaches up from them as far as it looks like the inside of one.
            guard axis == .vertical, let found = stride(from: to - 36, through: max(from, along - 34), by: -1).first(where: hasArrows) else { return nil }
            (arrows, from, to) = (found, found, found + 35)
            while from > 0, isInside(left, from - 1, level) { from -= 1 }
            guard along >= from else { return nil }
        }
        let trough = axis == .vertical ? from..<arrows : arrows + 35..<to
        // Only the knob has a white edge there.
        guard let start = trough.first(where: { level(left - 3, $0) == 3 }), let last = trough.last(where: { level(left - 3, $0) == 3 }) else { return nil }
        return NeXTScroller(axis: axis, span: from..<to, breadth: left - 4..<left + 14, trough: trough, knob: start..<last + 1,
                            back: arrows + 8, forward: arrows + 25)
    }

    /// A line across the part the knob moves in: of the knob, which is white at its first edge and black
    /// at its last, or of what it moves on, which is light and dark dots in turn.
    private static func isInside(_ left: Int, _ along: Int, _ level: Level) -> Bool {
        switch (level(left - 3, along), level(left - 2, along)) {
        case (3, _), (0, 0), (2, 1), (1, 2): true
        default: false
        }
    }


    /// The arrow, nine by nine, from its tip: half as wide as it is far from there, dark where a
    /// dot is half covered.
    private static func isArrow(_ left: Int, _ top: Int, _ reversed: Bool, _ level: Level) -> Bool {
        [0...3, 5...8].contains { half in
            half.allSatisfy { column in
                (0..<9).allSatisfy { row in
                    let away = abs(column - 4) * 2
                    return level(left + column, top + (reversed ? 8 - row : row)) == (away > row ? 2 : away == row ? 1 : 0)
                }
            }
        }
    }
}
