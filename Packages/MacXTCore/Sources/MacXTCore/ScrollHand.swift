// What the Mac's wheel or two fingers do in NeXTSTEP, which knows neither: a hand that works the
// scroller of what is under the pointer. From CLEANROOM_SPEC.md 8.6.
// Manual: none; how NEXTSTEP 3.3 takes it was measured there.

/// The hand has two ways, and both are the user's own.
///
/// It takes the knob and drags it. That is quick however far it goes, because the guest looks
/// only at where the knob is now; but in a long document one dot of the knob is many lines.
/// There it clicks the arrows, a line each. NeXTSTEP takes about a tenth of a second for each and
/// forgets none as long as the pointer stays there, so when more are wanted than it can keep up with, the hand takes the knob.
struct ScrollHand {
    enum Step: Equatable {
        case go(x: Int, y: Int)
        case button(down: Bool)
    }

    /// What an arrow scrolls by, near enough: a line of text.
    static let line = 14.0
    private static let linesInASecond = 9.0, mostLinesWaiting = 4.0
    /// Up to so many dots of the document for one of the knob, the knob is fine enough.
    private static let fineReach = 4.0

    private struct Knob {
        let scroller: NeXTScroller
        /// Where it was taken, along the axis, and how far the document has been scrolled since.
        let taken: Int
        var scrolled = 0.0

        /// Where the hand is to be: never further than the knob can go, so that turning round
        /// takes effect at once.
        mutating func place() -> Int {
            let grip = taken - scroller.knob.lowerBound
            let low = Double(scroller.trough.lowerBound + grip), high = Double(scroller.trough.upperBound - scroller.knob.count + grip)
            let wanted = max(low, min(high, Double(taken) + scrolled / scroller.reach))
            scrolled = (wanted - Double(taken)) * scroller.reach
            return Int(wanted.rounded())
        }
    }

    /// Where the pointer was, and is put back when the wheel rests; nil while nothing is scrolled.
    private(set) var home: (x: Int, y: Int)?
    private var axis = NeXTScroller.Axis.vertical
    private var knob: Knob?
    /// There is nothing to scroll here.
    private var idle = false
    /// Less than a line, not scrolled yet.
    private var rest = 0.0
    /// Clicks the guest has still to answer, at a time.
    private var waiting = 0.0, waitingSince = 0.0, clicksForward = true

    /// What is to be done to move what is at `pointer` by `dx`, `dy` dots.
    mutating func scroll(dx: Double, dy: Double, from pointer: (x: Int, y: Int), in picture: GuestPicture, now: Double) -> [Step] {
        if home == nil {
            guard dx != 0 || dy != 0 else { return [] }
            home = pointer
            axis = abs(dx) > abs(dy) ? .horizontal : .vertical
            idle = NeXTScroller.find(axis, at: pointer.x, pointer.y, in: picture) == nil
        }
        guard let home, !idle else { return [] }
        // What is shown goes one way when the knob goes the other.
        let distance = -(axis == .vertical ? dy : dx)
        if knob != nil { return drag(distance) }

        if rest * distance < 0 { rest = 0 }
        rest += distance
        guard let scroller = NeXTScroller.find(axis, at: home.x, home.y, in: picture) else { return [] }
        waiting = max(0, waiting - (now - waitingSince) * Self.linesInASecond)
        waitingSince = now
        let lines = (rest / Self.line).rounded(.towardZero)
        guard scroller.reach > Self.fineReach, waiting + abs(lines) <= Self.mostLinesWaiting else {
            // The guest forgets the clicks it has not answered when the pointer leaves the arrow.
            rest += waiting * Self.line * (clicksForward ? 1 : -1)
            let taken = (scroller.knob.lowerBound + scroller.knob.upperBound) / 2
            knob = Knob(scroller: scroller, taken: taken)
            let start = scroller.point(taken)
            return [.go(x: start.x, y: start.y), .button(down: true)] + drag(rest)
        }
        guard lines != 0 else { return [] }
        rest -= lines * Self.line
        // At the end there is nothing more to come.
        guard lines < 0 ? scroller.knob.lowerBound > scroller.trough.lowerBound + 2 : scroller.knob.upperBound < scroller.trough.upperBound - 2 else { return [] }
        if clicksForward != (lines > 0) { waiting = 0 }
        clicksForward = lines > 0
        waiting += abs(lines)
        let arrow = scroller.point(lines < 0 ? scroller.back : scroller.forward)
        return [.go(x: arrow.x, y: arrow.y)] + Array(repeating: [.button(down: true), .button(down: false)], count: Int(abs(lines))).joined()
    }

    private mutating func drag(_ distance: Double) -> [Step] {
        guard var knob else { return [] }
        knob.scrolled += distance
        let place = knob.scroller.point(knob.place())
        self.knob = knob
        return [.go(x: place.x, y: place.y)]
    }

    /// How long the wheel has to rest until the hand lets go. The pointer has to stay on an arrow
    /// until the guest has seen to the last click, or it does not count.
    func patience(now: Double) -> Double {
        max(0.3, waiting / Self.linesInASecond + 0.25)
    }

    /// The hand lets go, and the pointer is where it was.
    mutating func letGo() -> [Step] {
        guard let home else { return [] }
        defer { self = ScrollHand() }
        return idle ? [] : (knob == nil ? [] : [.button(down: false)]) + [.go(x: home.x, y: home.y)]
    }
}
