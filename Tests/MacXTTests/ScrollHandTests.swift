import AppKit
import EmulatorDisplay
import GuestScreen
import MetalKit
import Testing
@testable import MacXTCore

/// A screen on which NeXTSTEP's controls can be drawn, as on the screens they were read off.
private struct Canvas {
    static let width = 400, height = 300
    var levels = [UInt8](repeating: 1, count: width * height)

    mutating func fill(_ x: Range<Int>, _ y: Range<Int>, _ level: UInt8) {
        for row in y { for column in x { levels[row * Self.width + column] = level } }
    }

    /// A window with a scroller at its left, 20 wide with the frame, and white text to the right of it.
    mutating func window(_ x: Range<Int>, _ y: Range<Int>, knob: Range<Int>?, level axis: Bool = false) {
        fill(x, y, 0)
        fill(x.lowerBound + 1..<x.upperBound - 1, y.lowerBound + 1..<y.upperBound - 1, 3)
        if axis { return scroller(across: y.upperBound - 20, along: x, knob: knob, level: true) }
        scroller(across: x.lowerBound, along: y, knob: knob, level: false)
    }

    /// A window as the guest's WebBrowser has it: gray bars above and below, and between them the page with a
    /// scroller at the window's very edge, which has no frame of its own.
    mutating func browser(_ x: Range<Int>, _ y: Range<Int>, knob: Range<Int>) {
        fill(x, y, 0)
        fill(x.lowerBound + 1..<x.upperBound - 1, y.lowerBound + 1..<y.upperBound - 1, 2)
        fill(x.lowerBound + 20..<x.upperBound - 1, y.lowerBound + 31..<y.upperBound - 21, 3)
        scroller(across: x.lowerBound, along: y.lowerBound + 30..<y.upperBound - 20, knob: knob, level: false, framed: false)
    }

    private mutating func scroller(across: Int, along: Range<Int>, knob: Range<Int>?, level: Bool, framed: Bool = true) {
        func set(_ a: Int, _ b: Int, _ value: UInt8) { levels[level ? a * Self.width + b : b * Self.width + a] = value }
        let inside = along.lowerBound + 1..<along.upperBound - 1
        for b in along {
            for a in 0..<20 {
                let edge = a == 0 || a == 19 || !inside.contains(b), rim = a == 1 || a == 18
                set(across + a, b, edge ? (framed || a == 0 ? 0 : 2) : rim || (a + b) % 2 == 0 ? 2 : 1)
            }
        }
        guard let knob else { return }
        func box(_ b: Range<Int>) {
            for y in b { for a in 2..<18 {
                let first = y == b.lowerBound || a == 2, last = y == b.upperBound - 1 || a == 17
                set(across + a, y, y == b.upperBound - 1 ? 0 : first ? 3 : last ? 0 : 2)
            } }
        }
        box(knob)
        let arrows = level ? inside.lowerBound : inside.upperBound - 35
        for b in arrows..<arrows + 35 { for a in 1..<19 { set(across + a, b, 2) } }
        for (start, turned) in [(arrows + 1, false), (arrows + 18, true)] {
            box(start..<start + 16)
            for row in 0..<9 { for column in 0..<9 {
                let away = abs(column - 4) * 2
                set(across + 5 + column, start + 3 + (turned ? 8 - row : row), away > row ? 2 : away == row ? 1 : 0)
            } }
        }
    }

    /// The guest's pointer, black in white, its tip at `x`, `y`.
    mutating func pointer(_ x: Int, _ y: Int) {
        for row in 0..<16 { for column in 0..<min(11, row + 1) where y + row < Self.height && x + column < Self.width {
            levels[(y + row) * Self.width + x + column] = column == row || column == 0 ? 3 : 0
        } }
    }

    func picture(_ format: PictureFormat = .rgbx) -> GuestPicture {
        let pitch = Self.width + 32, row = format.rowBytes(width: pitch)
        var bytes = [UInt8](repeating: 0x5A, count: row * Self.height)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let level = levels[y * Self.width + x]
            switch format {
            case .gray2:
                let shift = 6 - UInt8(x % 4) * 2
                bytes[y * row + x / 4] = bytes[y * row + x / 4] & ~(3 << shift) | (3 - level) << shift
            case .rgb444:
                bytes[y * row + x * 2] = level * 0x55
                bytes[y * row + x * 2 + 1] = level * 0x50 | 7
            case .rgba, .rgbx:
                for part in 0..<3 { bytes[y * row + x * 4 + part] = level * 85 }
            }
        } }
        return GuestPicture(bytes: bytes, format: format, screen: ScreenSize(width: Self.width, height: Self.height), rowBytes: row)
    }
}

@Test func aScrollerIsFoundInEveryKindOfPicture() throws {
    var canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 60..<100)
    for format in [PictureFormat.gray2, .rgb444, .rgba, .rgbx] {
        let picture = canvas.picture(format)
        let found = try #require(NeXTScroller.find(.vertical, at: 120, 100, in: picture))
        #expect(found.span == 41..<239 && found.breadth == 31..<49 && found.trough == 41..<204 && found.knob == 60..<99)
        #expect(found.back == 212 && found.forward == 229 && found.point(212) == (40, 212))
        // On the scroller too, and at every height of it; not above, below, to the left, or in another window.
        for y in 41..<239 { #expect(NeXTScroller.find(.vertical, at: 40, y, in: picture) == found) }
        for (x, y) in [(120, 30), (120, 245), (20, 100), (260, 100), (0, 0), (399, 299)] { #expect(NeXTScroller.find(.vertical, at: x, y, in: picture) == nil) }
        #expect(NeXTScroller.find(.horizontal, at: 120, 100, in: picture) == nil)
    }
}

/// WebBrowser's scroller is at the very edge of its window, between two gray bars: the window's edge is its rim,
/// and goes on past both its ends.
@Test func aScrollerAtAWindowsEdgeIsFound() throws {
    var canvas = Canvas()
    canvas.browser(40..<360, 20..<280, knob: 90..<130)
    for format in [PictureFormat.gray2, .rgb444, .rgbx] {
        let picture = canvas.picture(format)
        let found = try #require(NeXTScroller.find(.vertical, at: 200, 150, in: picture))
        #expect(found.span == 51..<259 && found.breadth == 41..<59 && found.trough == 51..<224 && found.knob == 90..<129)
        #expect(found.back == 232 && found.forward == 249)
        // At every height of the page, and with the guest's pointer on the knob or an arrow; not beside the bars.
        for y in 51..<259 { #expect(NeXTScroller.find(.vertical, at: 200, y, in: picture) == found) }
        for along in [found.back, found.forward, 100] {
            var covered = canvas
            covered.pointer(50, along)
            #expect(NeXTScroller.find(.vertical, at: 50, along, in: covered.picture(format)) == found)
        }
        for y in [30, 45, 262, 275] { #expect(NeXTScroller.find(.vertical, at: 200, y, in: picture) == nil) }
    }
    // The hand works it as any other.
    var hand = ScrollHand()
    #expect(hand.scroll(dx: 0, dy: -400, from: (200, 150), in: canvas.picture(), now: 0).prefix(2) == [.go(x: 50, y: 109), .button(down: true)])
}

@Test func theNearestScrollerCountsAndAnEmptyOneNone() throws {
    var canvas = Canvas()
    canvas.window(10..<390, 10..<290, knob: 20..<60)
    canvas.window(150..<250, 50..<200, knob: 60..<80)
    canvas.window(260..<380, 50..<200, knob: nil)
    let picture = canvas.picture()
    #expect(NeXTScroller.find(.vertical, at: 100, 100, in: picture)?.breadth == 11..<29)
    #expect(NeXTScroller.find(.vertical, at: 200, 100, in: picture)?.breadth == 151..<169)
    #expect(NeXTScroller.find(.vertical, at: 300, 100, in: picture) == nil)      // its own has nothing to scroll
    #expect(NeXTScroller.find(.vertical, at: 200, 250, in: picture)?.breadth == 11..<29)
}

@Test func aLevelScrollerIsBelowWhatItScrolls() throws {
    var canvas = Canvas()
    canvas.window(30..<330, 40..<240, knob: 100..<200, level: true)
    let found = try #require(NeXTScroller.find(.horizontal, at: 200, 100, in: canvas.picture()))
    #expect(found.axis == .horizontal && found.breadth == 221..<239 && found.span == 31..<329 && found.trough == 66..<329)
    #expect(found.knob.lowerBound == 100 && found.back == 39 && found.forward == 56 && found.point(56) == (56, 230))
    #expect(NeXTScroller.find(.horizontal, at: 200, 30, in: canvas.picture()) == nil)
}

/// The guest's pointer is on the scroller while the hand is there.
@Test func aPointerOnAScrollerDoesNotHideIt() throws {
    var canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 60..<100)
    let plain = try #require(NeXTScroller.find(.vertical, at: 120, 100, in: canvas.picture()))
    for along in [plain.back, plain.forward, 80, 45] {
        var covered = canvas
        covered.pointer(40, along)
        #expect(NeXTScroller.find(.vertical, at: 120, 100, in: covered.picture()) == plain)
        #expect(NeXTScroller.find(.vertical, at: 40, along, in: covered.picture()) == plain)
    }
}

/// What the hand does to a short document is a drag; the knob goes no further than it can.
@Test func theHandDragsTheKnob() {
    var canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 60..<140)
    let picture = canvas.picture()
    var hand = ScrollHand()
    func go(_ steps: [ScrollHand.Step]) -> Int? { if case let .go(_, y)? = steps.last { y } else { nil } }
    let first = hand.scroll(dx: 0, dy: -10, from: (120, 100), in: picture, now: 0)
    #expect(first.prefix(2) == [.go(x: 40, y: first.grip), .button(down: true)] && first.count == 3)
    let start = first.grip
    #expect(go(first) == start + 4)                                     // 198 long, a knob of 79 or 80
    #expect(go(hand.scroll(dx: 0, dy: -10, from: (120, 100), in: picture, now: 0.1)) == start + 8)
    let end = go(hand.scroll(dx: 0, dy: -5000, from: (120, 100), in: picture, now: 0.2))!
    #expect((63...66).contains(end - start))                            // 204 is where the arrows begin
    #expect(go(hand.scroll(dx: 0, dy: 10, from: (120, 100), in: picture, now: 0.3)) == end - 4)     // round at once
    #expect(go(hand.scroll(dx: 0, dy: 5000, from: (120, 100), in: picture, now: 0.3)) == start - 19)
    #expect(hand.letGo() == [.button(down: false), .go(x: 120, y: 100)])
    #expect(hand.letGo() == [] && hand.home == nil)
}

@Test func theHandClicksInALongDocumentUntilItIsTooMuch() {
    var canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 60..<76)
    let picture = canvas.picture(), down = [ScrollHand.Step.go(x: 40, y: 229), .button(down: true), .button(down: false)]
    var hand = ScrollHand()
    func scroll(_ dy: Double, _ now: Double) -> [ScrollHand.Step] { hand.scroll(dx: 0, dy: dy, from: (120, 100), in: picture, now: now) }
    #expect(scroll(-10, 0) == [])
    #expect(scroll(-10, 0.1) == down)                                   // 20: a line, and 6 are kept
    #expect(scroll(-8, 0.5) == down)
    #expect(scroll(14, 1) == [.go(x: 40, y: 212)] + down[1...])         // up, and what was kept is not
    #expect(hand.patience(now: 1) > 0.3)
    #expect(scroll(-42, 3) == down + down[1...] + down[1...])
    // Three wait; three more are too many. The knob is taken, and makes up for all six.
    let grab = scroll(-42, 3)
    #expect(grab.count == 3 && grab[1] == .button(down: true) && grab[2] == .go(x: 40, y: grab.grip + 6))   // 84 / 13
    #expect(hand.letGo().first == .button(down: false))
    // Nothing is clicked at the end of the document, and nothing is done where nothing scrolls.
    canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 188..<204)          // as far down as it goes
    #expect(hand.scroll(dx: 0, dy: -14, from: (120, 100), in: canvas.picture(), now: 9) == [])
    #expect(hand.scroll(dx: 0, dy: 14, from: (120, 100), in: canvas.picture(), now: 9).count == 3)
    #expect(hand.letGo() == [.go(x: 120, y: 100)])
    #expect(hand.scroll(dx: 0, dy: -99, from: (300, 100), in: canvas.picture(), now: 10) == [] && hand.letGo() == [])
}

private extension [ScrollHand.Step] {
    /// Where the hand went first.
    var grip: Int { if case let .go(_, y)? = first { y } else { -1 } }
}

/// A guest whose window server does not listen yet drops the mouse's movement; once it does, the
/// next movement brings its pointer under the Mac's again.
@Test @MainActor func thePointerIsFoundAgainAfterTheGuestDroppedItsMovement() async throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Canvas.width, height: Canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = GuestView(frame: window.contentView!.bounds, device: renderer.device)
    view.isPaused = true
    window.contentView = view
    defer { view.releaseInput(); window.contentView = nil }
    view.screen = ScreenSize(width: Canvas.width, height: Canvas.height)
    window.setContentSize(NSSize(width: Canvas.width, height: Canvas.height))
    view.frame = window.contentView!.bounds
    var place = (x: 7, y: 9), listens = false, shown = true, corners = 0
    view.guestPicture = {
        var canvas = Canvas()
        if listens, shown { canvas.fill(place.x..<min(Canvas.width, place.x + 11), place.y..<min(Canvas.height, place.y + 16), 0) }
        return canvas.picture()
    }
    view.hasGuestPicture = true
    view.onInput = { input in
        if case .moveAlone = input { corners += 1 }
        guard listens else { return }
        switch input {
        case let .moveAlone(dx, dy): place = (max(0, place.x + dx), max(0, place.y + dy))
        case let .move(dx, dy): place = (place.x + dx, place.y + dy)
        default: break
        }
    }
    func move(_ x: Int, _ y: Int) async throws {
        view.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: Double(x) + 0.5, y: Double(Canvas.height - y) - 0.5),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        try await Task.sleep(for: .milliseconds(1450))
    }
    try await move(200, 100)
    #expect(place == (7, 9))
    listens = true
    try await move(260, 180)
    #expect(place == (260, 180))
    // Together, it is left alone: also when the guest hides its pointer until the mouse moves.
    corners = 0
    try await move(120, 60)
    shown = false
    _ = view.guestPicture?()
    view.onInput = { [emit = view.onInput] in shown = true; emit?($0) }
    try await move(220, 160)
    #expect(place == (220, 160) && corners == 0)
}

@Test @MainActor func theWheelMovesTheGuestsPointerAndPutsItBack() async throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Canvas.width, height: Canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = GuestView(frame: window.contentView!.bounds, device: renderer.device)
    view.isPaused = true
    window.contentView = view
    defer { view.releaseInput(); window.contentView = nil }
    view.screen = ScreenSize(width: Canvas.width, height: Canvas.height)
    window.setContentSize(NSSize(width: Canvas.width, height: Canvas.height))
    view.frame = window.contentView!.bounds
    var canvas = Canvas()
    canvas.window(30..<200, 40..<240, knob: 60..<140)
    let picture = canvas.picture()
    view.guestPicture = { picture }
    view.hasGuestPicture = true
    var place = (x: 0, y: 0), held = false, log: [String] = []
    view.onInput = { input in
        switch input {
        case let .moveAlone(dx, dy): place = (max(0, place.x + dx), max(0, place.y + dy))
        case let .move(dx, dy): place = (place.x + dx, place.y + dy)
        case let .button(_, down): held = down; log.append(down ? "down" : "up")
        case .key, .powerKey: Issue.record("no key is pressed")
        }
    }
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: Double(x) + 0.5, y: Double(Canvas.height - y) - 0.5), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }
    view.mouseMoved(with: try mouse(.mouseMoved, 120, 100))
    #expect(place == (120, 100))
    view.scroll(dx: 0, dy: -20)
    #expect(place.x == 40 && held)
    // The mouse shaking under the wheel changes nothing; moving it ends the scrolling.
    let there = place
    view.mouseMoved(with: try mouse(.mouseMoved, 123, 98))
    #expect(place == there && held)
    view.mouseMoved(with: try mouse(.mouseMoved, 150, 120))
    #expect(place == (150, 120) && !held)
    // A click lands where the pointer is, not on the scroller.
    view.scroll(dx: 0, dy: -20)
    log = []
    view.mouseDown(with: try mouse(.leftMouseDown, 150, 120))
    #expect(place == (150, 120) && log == ["up", "down"])
    // No wheel while a button is held; the wheel at rest lets go by itself.
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
    view.scrollWheel(with: wheel)
    #expect(place == (150, 120))
    view.mouseUp(with: try mouse(.leftMouseUp, 150, 120))
    view.scroll(dx: 0, dy: -20)
    #expect(held)
    try await Task.sleep(for: .seconds(1))
    #expect(!held && place == (150, 120))
}
