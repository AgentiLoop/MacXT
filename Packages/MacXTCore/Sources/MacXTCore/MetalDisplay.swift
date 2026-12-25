// Metal renderer subclass, window scales and the guest view's keyboard, modifier
// and pointer handling, written from CLEANROOM_SPEC.md (8.4, 8.5) only.

import EmulatorDisplay
import GuestBrowserHost
import GuestScreen
import MacXTMachine
import MetalKit
import NeXTdimension
import SwiftUI

// MARK: - Renderer

@MainActor
final class MetalDisplay: EmulatorDisplay.MetalDisplay {
    init(device: any MTLDevice) throws {
        let (w, h) = ScreenSize.standard.sides
        try super.init(device: device, width: w, height: h)
    }

    private(set) var hasGuestPicture = false {
        didSet {
            if hasGuestPicture != oldValue { onPictureAvailabilityChange?(hasGuestPicture) }
        }
    }
    var onPictureAvailabilityChange: ((Bool) -> Void)?
    /// The picture on the screen, for whoever has to find something in it.
    private(set) var picture: GuestPicture?

    func clearVideo() {
        hasGuestPicture = false
        picture = nil
        super.upload([85, 85, 85, 255], format: .rgbx, width: 1, height: 1, rowBytes: 4)
    }

    private func uploadPicture(_ bytes: [UInt8], format: PictureFormat, screen: ScreenSize, rowBytes: Int) {
        let (w, h) = screen.sides
        let row = format.rowBytes(width: w)
        guard bytes.count >= (h - 1) * rowBytes + row else { return clearVideo() }
        guard !Self.pictureIsWhite(bytes, format: format, width: w, height: h, rowBytes: rowBytes) else { return clearVideo() }
        super.upload(bytes, format: format, width: w, height: h, rowBytes: rowBytes)
        picture = GuestPicture(bytes: bytes, format: format, screen: screen, rowBytes: rowBytes)
        hasGuestPicture = !Self.pictureIsBlack(bytes, format: format, width: w, height: h, rowBytes: rowBytes)
    }

    // Ignore row padding and unused bits: only visible RGB determines a white flash.
    nonisolated static func pictureIsWhite(_ bytes: [UInt8], format: PictureFormat, width w: Int, height h: Int, rowBytes: Int) -> Bool {
        bytes.withUnsafeBufferPointer { pixels in
            for y in 0..<h {
                let start = y * rowBytes
                switch format {
                case .gray2:
                    for byte in 0..<(w / 4) where pixels[start + byte] != 0 { return false }
                    let tail = w & 3
                    if tail != 0, pixels[start + w / 4] >> (8 - tail * 2) != 0 { return false }
                case .rgb444:
                    for x in 0..<w where pixels[start + x * 2] != 255 || pixels[start + x * 2 + 1] & 0xF0 != 0xF0 { return false }
                case .rgba, .rgbx:
                    for x in 0..<w {
                        let p = start + x * 4
                        if pixels[p] != 255 || pixels[p + 1] != 255 || pixels[p + 2] != 255 { return false }
                    }
                }
            }
            return true
        }
    }

    nonisolated static func pictureIsBlack(_ bytes: [UInt8], format: PictureFormat, width w: Int, height h: Int, rowBytes: Int) -> Bool {
        bytes.withUnsafeBufferPointer { pixels in
            for y in 0..<h {
                let start = y * rowBytes
                switch format {
                case .gray2:
                    for byte in 0..<(w / 4) where pixels[start + byte] != 255 { return false }
                    let tail = w & 3
                    if tail != 0, pixels[start + w / 4] >> (8 - tail * 2) != (1 << (tail * 2)) - 1 { return false }
                case .rgb444:
                    for x in 0..<w where pixels[start + x * 2] != 0 || pixels[start + x * 2 + 1] & 0xF0 != 0 { return false }
                case .rgba, .rgbx:
                    for x in 0..<w {
                        let p = start + x * 4
                        if pixels[p] != 0 || pixels[p + 1] != 0 || pixels[p + 2] != 0 { return false }
                    }
                }
            }
            return true
        }
    }

    func upload(_ pixels: [UInt8], screen: ScreenSize = .standard) {
        uploadPicture(pixels, format: .rgba, screen: screen, rowBytes: screen.width * 4)
    }

    /// The CPU board's video memory as it lies; absent or entirely white video is black.
    func upload(video: [UInt8], color: Bool, turbo: Bool, screen: ScreenSize) {
        let format: PictureFormat = color ? .rgb444 : .gray2
        let pitch = NeXTMachine.rowPixels(color: color, turbo: turbo, screen: screen)
        uploadPicture(video, format: format, screen: screen, rowBytes: format.rowBytes(width: pitch))
    }

    /// The NeXTdimension board's video memory; a blanked display is black.
    func upload(board vram: [UInt8], enabled: Bool, screen: ScreenSize) {
        guard enabled else { return clearVideo() }
        uploadPicture(vram, format: .rgbx, screen: screen, rowBytes: DimensionBoard.rowPixels(screen) * 4)
    }
}

// MARK: - Window percentages

extension ScreenSize {
    static let windowScales = Array(stride(from: 50, through: 150, by: 25)) + [200]

    fileprivate var sides: (Int, Int) { (width, height) }

    func windowContentSize(percent: Int) -> CGSize {
        let part = { (whole: Int) -> CGFloat in CGFloat(whole * percent / 100) }
        return CGSize(width: part(width), height: part(height))
    }

    /// The scale a window is first given: 100 %, or the largest smaller step that `fits`
    /// says the Mac's screen has room for; the smallest step when none has.
    static func startingWindowScale(fits: (Int) -> Bool) -> Int {
        let steps = windowScales.filter { $0 <= 100 }
        return steps.last(where: fits) ?? steps.first ?? 100
    }

    func windowScale(contentSize: CGSize) -> Int? {
        for percent in Self.windowScales {
            let ideal = windowContentSize(percent: percent)
            let gaps = [ideal.width - contentSize.width, ideal.height - contentSize.height]
            if gaps.allSatisfy({ abs($0) < 1 }) { return percent }
        }
        return nil
    }
}

// MARK: - Keyboard translation

/// Mac virtual key numbers → NeXT keyboard codes, and Mac modifier flags → the NeXT byte.
private enum KeyLayout {
    static let escapeKey: UInt16 = 53
    static let quitKey: UInt16 = 12

    /// Mac keys 0 through 53 in order; a zero entry is a key the NeXT keyboard lacks.
    private static let mainBlock: [UInt8] = [
        0x39, 0x3A, 0x3B, 0x3C, 0x40, 0x3D, 0x31, 0x32, 0x33, 0x34, 0x00, 0x35, 0x42, 0x43,
        0x44, 0x45, 0x47, 0x48, 0x4A, 0x4B, 0x4C, 0x4D, 0x4F, 0x50, 0x1C, 0x1F, 0x4E, 0x1D,
        0x1E, 0x20, 0x04, 0x07, 0x46, 0x05, 0x06, 0x08, 0x2A, 0x2D, 0x3F, 0x2B, 0x3E, 0x2C,
        0x03, 0x2E, 0x30, 0x37, 0x36, 0x2F, 0x41, 0x38, 0x26, 0x1B, 0x00, 0x49,
    ]

    /// Keypad and arrow keys, scattered higher up the Mac's numbering.
    private static let scattered: KeyValuePairs<UInt16, UInt8> = [
        65: 0x0C, 67: 0x25, 69: 0x15, 75: 0x28, 76: 0x0D, 78: 0x24, 81: 0x27, 82: 0x0B,
        83: 0x11, 84: 0x17, 85: 0x14, 86: 0x12, 87: 0x18, 88: 0x13, 89: 0x21, 91: 0x22,
        92: 0x23, 123: 0x09, 124: 0x10, 125: 0x0F, 126: 0x16,
    ]

    private static let lookup: [UInt16: UInt8] = {
        var map = [UInt16: UInt8]()
        for (index, code) in mainBlock.enumerated() where code != 0 { map[UInt16(index)] = code }
        for (mac, next) in scattered { map[mac] = next }
        return map
    }()

    static func nextCode(for macKey: UInt16) -> UInt8? { lookup[macKey] }

    /// One Mac modifier: the NeXT bits naming its left/right keys, and the bit used when
    /// the event does not say which side.
    private struct Rule {
        let flag: NSEvent.ModifierFlags
        let sideBits: UInt8
        let plainBit: UInt8
    }

    private static let rules = [
        Rule(flag: .control, sideBits: 0, plainBit: 0x01),
        Rule(flag: .shift, sideBits: 0x06, plainBit: 0x02),
        Rule(flag: .capsLock, sideBits: 0, plainBit: 0x02),
        Rule(flag: .command, sideBits: 0x18, plainBit: 0x08),
        Rule(flag: .option, sideBits: 0x60, plainBit: 0x20),
    ]

    static func modifierByte(_ flags: NSEvent.ModifierFlags) -> UInt8 {
        let deviceBits = UInt8(truncatingIfNeeded: flags.rawValue) & 0x7E
        return rules.reduce(into: UInt8(0)) { byte, rule in
            guard flags.contains(rule.flag) else { return }
            let sided = deviceBits & rule.sideBits
            byte |= sided == 0 ? rule.plainBit : sided
        }
    }
}

/// What the machine has been told is held down.
private struct KeyLedger {
    private var pressed = Set<UInt8>()
    private(set) var modifiers: UInt8 = 0

    mutating func record(_ code: UInt8, down: Bool, modifiers byte: UInt8) -> Emulator.Input {
        if down { pressed.insert(code) } else { pressed.remove(code) }
        modifiers = byte
        return .key(code, modifiers: byte, down: down)
    }

    mutating func shiftModifiers(to byte: UInt8) -> Emulator.Input? {
        let before = modifiers
        guard byte != before else { return nil }
        modifiers = byte
        return .key(0, modifiers: byte, down: byte & ~before != 0)
    }

    mutating func letGo() -> [Emulator.Input] {
        var out = pressed.sorted().map { Emulator.Input.key($0, modifiers: modifiers, down: false) }
        if modifiers != 0 { out.append(.key(0, modifiers: 0, down: false)) }
        pressed.removeAll()
        modifiers = 0
        return out
    }
}

/// Mouse deltas in Mac points become whole guest pixels; the fractions carry over.
private struct MotionCarry {
    private var pending = (x: CGFloat(0), y: CGFloat(0))

    mutating func reset() { pending = (0, 0) }

    mutating func add(_ dx: CGFloat, _ dy: CGFloat, pointsPerPixel ratio: CGFloat) -> (dx: Int, dy: Int)? {
        pending.x += dx / ratio
        pending.y += dy / ratio
        let whole = (dx: Int(pending.x), dy: Int(pending.y))
        pending.x -= CGFloat(whole.dx)
        pending.y -= CGFloat(whole.dy)
        return whole.dx == 0 && whole.dy == 0 ? nil : whole
    }
}

private extension NSWindow {
    var usableArea: NSRect? { (screen ?? NSScreen.main)?.visibleFrame }

    func outerFrame(holding content: CGSize) -> NSRect {
        frameRect(forContentRect: NSRect(origin: .zero, size: content))
    }
}

// MARK: - Guest view

final class GuestView: MTKView {
    var onInput: ((Emulator.Input) -> Void)?
    var onCaptureChange: ((Bool) -> Void)?
    var onScaleChange: ((Int?) -> Void)?
    /// What the guest shows, for the wheel to find a scroller in.
    var guestPicture: (() -> GuestPicture?)?
    var screen = ScreenSize.standard {
        didSet { if screen != oldValue { guestPointer = nil; refit(); arrangePages() } }
    }
    private(set) var captured = false
    var hasGuestPicture = false {
        didSet {
            guard hasGuestPicture != oldValue else { return }
            guestPointer = nil
            pages.forEach { $0.isHidden = !hasGuestPicture }
            if !hasGuestPicture { releaseInput() }
        }
    }

    private var ledger = KeyLedger()
    private var carry = MotionCarry()
    private var pointerArea: NSTrackingArea?
    private var keyboardMonitor: Any?
    let closeGuard = CloseGuard()

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func emit(_ inputs: Emulator.Input?...) { inputs.compactMap { $0 }.forEach { onInput?($0) } }

    // Keys

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyLayout.escapeKey, captured {
            releaseInput()
            return
        }
        if event.isARepeat { return }
        pass(event, down: true)
    }

    override func keyUp(with event: NSEvent) { pass(event, down: false) }

    private func pass(_ event: NSEvent, down: Bool) {
        guard let code = KeyLayout.nextCode(for: event.keyCode) else { return }
        emit(ledger.record(code, down: down, modifiers: KeyLayout.modifierByte(event.modifierFlags)))
        if down { noticeCopy(event) }
    }

    override func flagsChanged(with event: NSEvent) {
        emit(ledger.shiftModifiers(to: KeyLayout.modifierByte(event.modifierFlags)))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hasKeys,
              event.modifierFlags.contains(.command),
              pointerIsGuests || event.keyCode != KeyLayout.quitKey,
              let code = KeyLayout.nextCode(for: event.keyCode) else { return false }
        let byte = KeyLayout.modifierByte(event.modifierFlags)
        emit(.key(code, modifiers: byte, down: true), .key(code, modifiers: byte, down: false))
        noticeCopy(event)
        return true
    }

    /// Command-C and Command-X, by the places of these keys: the guest's keyboard is a US one.
    private func noticeCopy(_ event: NSEvent) {
        if event.modifierFlags.contains(.command), [7, 8].contains(event.keyCode) { onClipboard?(.copyPressed) }
    }

    private func dropHeldKeys() { ledger.letGo().forEach { onInput?($0) } }

    // Pointer
    //
    // By default the guest's pointer follows the Mac's over the guest screen, with the Mac's
    // hidden there, and nothing is captured. NeXTSTEP only takes relative motion and keeps
    // no position the host can write, so the view remembers where it has put the guest's
    // pointer and sends the difference; the machine already compensates NeXTSTEP's
    // acceleration exactly. The guest's pointer is first pushed into the top left corner,
    // where it stops, so that both start from a known place; this happens again whenever
    // the Mac's pointer enters the view (the guest may have moved its pointer, or restarted)
    // and when the screen size changes. Setting the `CaptureGuestPointer` default brings
    // back click-to-capture, released with Escape.

    private let followsHostPointer = !UserDefaults.standard.bool(forKey: "CaptureGuestPointer")
    /// Where the guest's pointer is, in guest pixels from the top left, or nil until it has
    /// been pushed into the corner.
    private var guestPointer: (x: Int, y: Int)?
    private var heldButtons = 0 {
        didSet {
            guard heldButtons == 0, oldValue > 0 else { return }
            pressedOutsidePages = nil
            pages.forEach { $0.land() }
        }
    }
    /// Where the button that is held was pressed, if that was not on a web page.
    private var pressedOutsidePages: NSPoint?
    /// Moments at which what is copied may have to go to the guest or come from it.
    enum ClipboardMoment { case cameToFront, left, copyPressed }
    var onClipboard: ((ClipboardMoment) -> Void)?
    private(set) var hostCursorHidden = false
    private var wasOverPage = false
    /// The picture is the NeXTdimension's, not the CPU board's.
    var showsBoard = false {
        didSet { if showsBoard != oldValue { arrangePages() } }
    }

    /// Where the guest screen is drawn in the view: scaled to fit, centred.
    private var screenRect: NSRect {
        let scale = min(bounds.width / CGFloat(screen.width), bounds.height / CGFloat(screen.height))
        let size = NSSize(width: CGFloat(screen.width) * scale, height: CGFloat(screen.height) * scale)
        return NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Keys belong to the guest (Command keys included) while the pointer is the guest's.
    private var pointerIsGuests: Bool {
        if captured { return true }
        guard hasGuestPicture, followsHostPointer, let window else { return false }
        return heldButtons > 0 || screenRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Whether the Mac's pointer may be hidden and held: for the app alone, not for tests, which run
    /// while somebody uses the Mac.
    static var ownsHostCursor = false

    private static func showHostCursor(_ shown: Bool) {
        guard ownsHostCursor else { return }
        if shown { NSCursor.unhide() } else { NSCursor.hide() }
    }

    private static func tieHostCursor(_ tied: Bool) -> Bool {
        !ownsHostCursor || CGAssociateMouseAndMouseCursorPosition(tied ? 1 : 0) == .success
    }

    private func setHostCursorHidden(_ hidden: Bool) {
        guard hidden != hostCursorHidden else { return }
        hostCursorHidden = hidden
        Self.showHostCursor(!hidden)
    }

    /// Moves the guest's pointer to the guest pixel under the Mac's, kept on the screen.
    private func followHostPointer(_ event: NSEvent) {
        guard hasGuestPicture else {
            setHostCursorHidden(false)
            return
        }
        let area = screenRect
        guard area.width > 0, area.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        showCursor(at: point)
        let x = Int((point.x - area.minX) / area.width * CGFloat(screen.width))
        let y = Int((isFlipped ? point.y - area.minY : area.maxY - point.y) / area.height * CGFloat(screen.height))
        if let home = hand.home {
            // A wheel is not turned without the mouse shaking a little.
            guard heldButtons > 0 || abs(x - home.x) + abs(y - home.y) > 8 else { return }
            endScrolling()
        }
        watchPointer()
        movePointer(to: (x: max(0, min(screen.width - 1, x)), y: max(0, min(screen.height - 1, y))))
    }

    /// NeXTSTEP drops the mouse's movement while no window server runs: at startup, and between a
    /// logout and the next login. The guest's pointer is then not where it was put. So when a
    /// movement has come to rest, the pointer has to have left the place it set out from or be
    /// seen at the one it went to; if the picture is the same at both, it starts from the corner again.
    private var departure: (from: (x: Int, y: Int), picture: GuestPicture)?
    private var arrival: DispatchWorkItem?
    var guestIsPaused: (() -> Bool)?

    private func watchPointer() {
        arrival?.cancel()
        guard heldButtons == 0, !wasOverPage, guestIsPaused?() != true, let guestPointer else { return departure = nil }
        if departure == nil, let picture = guestPicture?() { departure = (guestPointer, picture) }
        let check = DispatchWorkItem { [weak self] in self?.checkPointer() }
        arrival = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: check)
    }

    private func checkPointer() {
        defer { departure = nil }
        guard let departure, let place = guestPointer, heldButtons == 0, hand.home == nil, !wasOverPage, guestIsPaused?() != true,
              max(abs(place.x - departure.from.x), abs(place.y - departure.from.y)) >= 32, let picture = guestPicture?(),
              picture.matches(departure.picture, around: departure.from), picture.matches(departure.picture, around: place) else { return }
        guestPointer = nil
        movePointer(to: place)
    }

    private func movePointer(to target: (x: Int, y: Int)) {
        let from: (x: Int, y: Int)
        if let known = guestPointer {
            from = known
        } else {
            emit(.moveAlone(dx: -(screen.width + 64), dy: -(screen.height + 64)))
            from = (0, 0)
        }
        guestPointer = target
        if target.x != from.x || target.y != from.y { emit(.move(dx: target.x - from.x, dy: target.y - from.y)) }
    }

    // The wheel
    //
    // NeXTSTEP knows none. Its scrollers do what one would, so the wheel works them, as ScrollHand
    // describes: the guest's pointer goes there and comes back when the wheel rests. A web page is the
    // Mac's own, shown in the glass or drawn by the guest from pictures, and gets the wheel itself.

    private var hand = ScrollHand()
    private var handRests: DispatchWorkItem?
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let page = pages.first(where: { $0.isThere(at: point) }) { return page.scroll(event) }
        let area = screenRect
        guard followsHostPointer, hasGuestPicture, heldButtons == 0, area.width > 0 else { return }
        // A trackpad moves by points, a wheel by lines.
        let unit = event.hasPreciseScrollingDeltas ? Double(screen.width) / area.width : ScrollHand.line
        if hand.home == nil { followHostPointer(event) }
        scroll(dx: event.scrollingDeltaX * unit, dy: event.scrollingDeltaY * unit)
    }

    /// What is under the pointer is to move by so many dots of the guest's.
    func scroll(dx: Double, dy: Double) {
        guard let pointer = guestPointer, let picture = guestPicture?() else { return }
        let now = clock()
        perform(hand.scroll(dx: dx, dy: dy, from: pointer, in: picture, now: now))
        handRests?.cancel()
        let rest = DispatchWorkItem { [weak self] in self?.endScrolling() }
        handRests = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + hand.patience(now: now), execute: rest)
    }

    func endScrolling() {
        handRests?.cancel()
        handRests = nil
        perform(hand.letGo())
    }

    private func perform(_ steps: [ScrollHand.Step]) {
        for step in steps {
            switch step {
            case let .go(x, y): movePointer(to: (x, y))
            case let .button(down): emit(.button(left: true, down: down))
            }
        }
    }

    private func press(left: Bool, down: Bool, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if down, heldButtons == 0, !pageIsSeen(at: point) { pressedOutsidePages = point }
        heldButtons = max(0, heldButtons + (down ? 1 : -1))
        followHostPointer(event)
        emit(.button(left: left, down: down))
    }

    override func mouseDown(with event: NSEvent) {
        takeKeys(event)
        if followsHostPointer {
            press(left: true, down: true, event)
        } else if captured {
            emit(.button(left: true, down: true))
        } else {
            grabPointer(event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if followsHostPointer { return press(left: true, down: false, event) }
        buttonIfCaptured(left: true, down: false)
    }
    override func rightMouseDown(with event: NSEvent) {
        if followsHostPointer { takeKeys(event); return press(left: false, down: true, event) }
        buttonIfCaptured(left: false, down: true)
    }
    override func rightMouseUp(with event: NSEvent) {
        if followsHostPointer { return press(left: false, down: false, event) }
        buttonIfCaptured(left: false, down: false)
    }
    override func mouseMoved(with event: NSEvent) { slide(event) }
    override func mouseDragged(with event: NSEvent) { slide(event) }
    override func rightMouseDragged(with event: NSEvent) { slide(event) }

    override func mouseEntered(with event: NSEvent) {
        guard followsHostPointer else { return }
        endScrolling()
        guestPointer = nil
        departure = nil
        followHostPointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        if followsHostPointer, heldButtons == 0 { setHostCursorHidden(false) }
    }

    private func buttonIfCaptured(left: Bool, down: Bool) {
        guard captured else { return }
        emit(.button(left: left, down: down))
    }

    private func slide(_ event: NSEvent) {
        if let start = pressedOutsidePages { pages.forEach { $0.dragged(from: start) } }
        if followsHostPointer { return followHostPointer(event) }
        guard captured, bounds.width > 0, bounds.height > 0 else { return }
        let ratio = min(bounds.width / CGFloat(screen.width), bounds.height / CGFloat(screen.height))
        guard let step = carry.add(event.deltaX, event.deltaY, pointsPerPixel: ratio) else { return }
        emit(.move(dx: step.dx, dy: step.dy))
    }

    private func grabPointer(_ event: NSEvent) {
        guard hasGuestPicture, window?.isKeyWindow == true,
              Self.tieHostCursor(false) else { return }
        captured = true
        carry.reset()
        Self.showHostCursor(false)
        flagsChanged(with: event)
        onCaptureChange?(true)
    }

    func releaseInput() {
        endScrolling()
        if followsHostPointer {
            setHostCursorHidden(false)
            if heldButtons > 0 {
                heldButtons = 0
                emit(.button(left: true, down: false), .button(left: false, down: false))
            }
            return
        }
        guard captured else { return }
        captured = false
        _ = Self.tieHostCursor(true)
        Self.showHostCursor(true)
        emit(.button(left: true, down: false), .button(left: false, down: false))
        dropHeldKeys()
        onCaptureChange?(false)
    }

    // Window

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = pointerArea { removeTrackingArea(old) }
        let fresh = NSTrackingArea(rect: .zero,
                                   options: [.inVisibleRect, .activeInKeyWindow, .enabledDuringMouseDrag, .mouseMoved, .mouseEnteredAndExited],
                                   owner: self, userInfo: nil)
        addTrackingArea(fresh)
        pointerArea = fresh
    }

    private static let keyboardThieves: [NSNotification.Name] = [
        NSMenu.didBeginTrackingNotification, NSApplication.didResignActiveNotification,
    ]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let hub = NotificationCenter.default
        hub.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        hub.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        Self.keyboardThieves.forEach { hub.removeObserver(self, name: $0, object: nil) }
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        guard let host = window else { return }
        // While the pointer is the guest's (captured, or over the guest screen), every key
        // belongs to the guest: host menu shortcuts (Command-Q included) never see it. Escape
        // releases a capture.
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                if PagePane.isPages(event) { return true }
                guard let self, let window = self.window, window.isKeyWindow, self.pointerIsGuests,
                      (event.window ?? NSApp.keyWindow) === window, self.hasKeys else { return false }
                switch event.type {
                case .keyDown: self.keyDown(with: event)
                case .keyUp: self.keyUp(with: event)
                case .flagsChanged: self.flagsChanged(with: event)
                default: break
                }
                return true
            }
            return consumed ? nil : event
        }
        host.backgroundColor = NSColor(srgbRed: 1.0 / 3, green: 1.0 / 3, blue: 1.0 / 3, alpha: 1)
        layer?.backgroundColor = NSColor(srgbRed: 1.0 / 3, green: 1.0 / 3, blue: 1.0 / 3, alpha: 1).cgColor
        layer?.isOpaque = true
        hub.addObserver(self, selector: #selector(hostWindowResignedKey(_:)),
                        name: NSWindow.didResignKeyNotification, object: host)
        hub.addObserver(self, selector: #selector(hostWindowBecameKey(_:)),
                        name: NSWindow.didBecomeKeyNotification, object: host)
        for name in Self.keyboardThieves {
            hub.addObserver(self, selector: #selector(keyboardWentElsewhere(_:)), name: name, object: nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window.map(closeGuard.watch)        // SwiftUI has set its own by now
            window?.styleMask.remove(.fullSizeContentView)
            refit()
        }
    }

    @objc private func hostWindowBecameKey(_ note: Notification) { onClipboard?(.cameToFront) }

    @objc private func hostWindowResignedKey(_ note: Notification) {
        onClipboard?(.left)
        releaseInput()
        dropHeldKeys()
    }

    @objc private func keyboardWentElsewhere(_ note: Notification) {
        if note.name == NSApplication.didResignActiveNotification { releaseInput() }
        dropHeldKeys()
    }

    private func refit() {
        guard let host = window else { return }
        host.contentAspectRatio = NSSize(width: screen.width, height: screen.height)
        // With no display to measure against, the guest's own size.
        setScale(host.usableArea == nil ? 100 : ScreenSize.startingWindowScale(fits: fits))
        tellScale()
    }

    func setScale(_ percent: Int) {
        guard let host = window, !host.styleMask.contains(.fullScreen) else { return }
        var target = host.outerFrame(holding: screen.windowContentSize(percent: percent))
        target.origin = NSPoint(x: host.frame.minX, y: host.frame.maxY - target.height)
        if let area = host.usableArea {
            let pin = { (value: CGFloat, low: CGFloat, high: CGFloat) in max(low, min(value, high)) }
            target.origin.x = pin(target.origin.x, area.minX, area.maxX - target.width)
            target.origin.y = pin(target.origin.y, area.minY, area.maxY - target.height)
        }
        host.setFrame(target, display: true)
    }

    func fits(_ percent: Int) -> Bool {
        guard let host = window, let area = host.usableArea else { return false }
        let needed = host.outerFrame(holding: screen.windowContentSize(percent: percent)).size
        return needed.width <= area.width && needed.height <= area.height
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrangePages()
        tellScale()
    }

    private func tellScale() { onScaleChange?(screen.windowScale(contentSize: frame.size)) }
}

// MARK: - Web pages above the picture

/// The guest's WebBrowser has the Mac show the page itself where its window is. The keyboard
/// and the mouse stay the guest's, which hands on what is meant for the page; only the wheel,
/// which NeXTSTEP does not know, goes to the page directly.
extension GuestView: PageGlass {
    private var pages: [PagePane] { subviews.compactMap { $0 as? PagePane } }

    var guestScreenRect: NSRect { screenRect }

    /// Over a page the guest's own pointer is out of sight and the Mac's takes its place, so the
    /// two have to be together: a captured pointer is nowhere on the Mac's screen.
    var takesPages: Bool { followsHostPointer }

    func shows(width: Int, height: Int, deep: Bool) -> Bool {
        screen.width == width && screen.height == height && deep == showsBoard
    }

    var dragsOutsidePages: Bool { pressedOutsidePages != nil }

    func pagesMoved() {
        guard followsHostPointer, hasGuestPicture, let window, window.isKeyWindow else { return }
        showCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview is PagePane { subview.isHidden = !hasGuestPicture }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    private func arrangePages() { pages.forEach { $0.arrange() } }

    /// The machine was reset: nothing it had on its screen is there any more.
    func removePages() {
        if pages.contains(where: \.hasKeys) { window?.makeFirstResponder(self) }
        pages.forEach { $0.removeFromSuperview() }
    }

    private func pageIsSeen(at point: NSPoint) -> Bool { pages.contains { $0.isSeen(at: point) } }

    /// Keys come here, or to a page, which passes them back.
    private var hasKeys: Bool { window?.firstResponder === self || pages.contains(where: \.hasKeys) }

    /// A click on a page leaves it the focus, or its caret would blink away for a moment.
    private func takeKeys(_ event: NSEvent) {
        if pages.contains(where: \.hasKeys), pageIsSeen(at: convert(event.locationInWindow, from: nil)) { return }
        window?.makeFirstResponder(self)
    }

    /// The Mac's pointer is hidden over the guest's screen, where the guest shows its own,
    /// except over a page, which is above the guest's.
    private func showCursor(at point: NSPoint) {
        let isOverPage = pageIsSeen(at: point)
        setHostCursorHidden(!isOverPage && (heldButtons > 0 || screenRect.contains(point)))
        if wasOverPage && !isOverPage { NSCursor.arrow.set() }      // the page may have set another
        wasOverPage = isOverPage
    }
}

// MARK: - SwiftUI host

struct MetalScreen: NSViewRepresentable {
    let session: EmulatorSession

    func makeNSView(context: Context) -> GuestView {
        let renderer = session.renderer
        let view = GuestView(frame: .zero, device: renderer?.device)
        view.delegate = renderer
        view.hasGuestPicture = renderer?.hasGuestPicture ?? false
        renderer?.onPictureAvailabilityChange = { [weak view] available in
            view?.hasGuestPicture = available
        }
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 1.0 / 3, green: 1.0 / 3, blue: 1.0 / 3, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        renderer?.restingView = view
        session.attach(view)
        return view
    }

    func updateNSView(_ view: GuestView, context: Context) {}
}
