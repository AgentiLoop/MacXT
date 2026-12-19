// Metal renderer subclass, window scales and the guest view's keyboard, modifier
// and mouse-capture handling, written from CLEANROOM_SPEC.md (8.4, 8.5) only.

import EmulatorDisplay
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

    func clearVideo() {
        super.upload([85, 85, 85, 255], format: .rgbx, width: 1, height: 1, rowBytes: 4)
    }

    private func uploadPicture(_ bytes: [UInt8], format: PictureFormat, screen: ScreenSize, rowBytes: Int) {
        let (w, h) = screen.sides
        let row = format.rowBytes(width: w)
        guard bytes.count >= (h - 1) * rowBytes + row else { return clearVideo() }
        guard !Self.pictureIsWhite(bytes, format: format, width: w, height: h, rowBytes: rowBytes) else { return clearVideo() }
        super.upload(bytes, format: format, width: w, height: h, rowBytes: rowBytes)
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
    var screen = ScreenSize.standard {
        didSet { if screen != oldValue { refit() } }
    }
    private(set) var captured = false

    private var ledger = KeyLedger()
    private var carry = MotionCarry()
    private var pointerArea: NSTrackingArea?
    private var keyboardMonitor: Any?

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
    }

    override func flagsChanged(with event: NSEvent) {
        emit(ledger.shiftModifiers(to: KeyLayout.modifierByte(event.modifierFlags)))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              event.modifierFlags.contains(.command),
              captured || event.keyCode != KeyLayout.quitKey,
              let code = KeyLayout.nextCode(for: event.keyCode) else { return false }
        let byte = KeyLayout.modifierByte(event.modifierFlags)
        emit(.key(code, modifiers: byte, down: true), .key(code, modifiers: byte, down: false))
        return true
    }

    private func dropHeldKeys() { ledger.letGo().forEach { onInput?($0) } }

    // Pointer

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if captured {
            emit(.button(left: true, down: true))
        } else {
            grabPointer(event)
        }
    }

    override func mouseUp(with event: NSEvent) { buttonIfCaptured(left: true, down: false) }
    override func rightMouseDown(with event: NSEvent) { buttonIfCaptured(left: false, down: true) }
    override func rightMouseUp(with event: NSEvent) { buttonIfCaptured(left: false, down: false) }
    override func mouseMoved(with event: NSEvent) { slide(event) }
    override func mouseDragged(with event: NSEvent) { slide(event) }
    override func rightMouseDragged(with event: NSEvent) { slide(event) }

    private func buttonIfCaptured(left: Bool, down: Bool) {
        guard captured else { return }
        emit(.button(left: left, down: down))
    }

    private func slide(_ event: NSEvent) {
        guard captured, bounds.width > 0, bounds.height > 0 else { return }
        let ratio = min(bounds.width / CGFloat(screen.width), bounds.height / CGFloat(screen.height))
        guard let step = carry.add(event.deltaX, event.deltaY, pointsPerPixel: ratio) else { return }
        emit(.move(dx: step.dx, dy: step.dy))
    }

    private func grabPointer(_ event: NSEvent) {
        guard window?.isKeyWindow == true,
              CGAssociateMouseAndMouseCursorPosition(0) == .success else { return }
        captured = true
        carry.reset()
        NSCursor.hide()
        flagsChanged(with: event)
        onCaptureChange?(true)
    }

    func releaseInput() {
        guard captured else { return }
        captured = false
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        emit(.button(left: true, down: false), .button(left: false, down: false))
        dropHeldKeys()
        onCaptureChange?(false)
    }

    // Window

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = pointerArea { removeTrackingArea(old) }
        let fresh = NSTrackingArea(rect: .zero,
                                   options: [.inVisibleRect, .activeInKeyWindow, .enabledDuringMouseDrag, .mouseMoved],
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
        Self.keyboardThieves.forEach { hub.removeObserver(self, name: $0, object: nil) }
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        guard let host = window else { return }
        // While the pointer is captured, every key belongs to the guest: host menu shortcuts
        // (Command-Q included) never see it. Escape releases the capture.
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isKeyWindow, self.captured,
                      (event.window ?? NSApp.keyWindow) === window, window.firstResponder === self else { return false }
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
        for name in Self.keyboardThieves {
            hub.addObserver(self, selector: #selector(keyboardWentElsewhere(_:)), name: name, object: nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.styleMask.remove(.fullSizeContentView)
            refit()
        }
    }

    @objc private func hostWindowResignedKey(_ note: Notification) {
        releaseInput()
        dropHeldKeys()
    }

    @objc private func keyboardWentElsewhere(_ note: Notification) { dropHeldKeys() }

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
        tellScale()
    }

    private func tellScale() { onScaleChange?(screen.windowScale(contentSize: frame.size)) }
}

// MARK: - SwiftUI host

struct MetalScreen: NSViewRepresentable {
    let session: EmulatorSession

    func makeNSView(context: Context) -> GuestView {
        let renderer = session.renderer
        let view = GuestView(frame: .zero, device: renderer?.device)
        view.delegate = renderer
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 1.0 / 3, green: 1.0 / 3, blue: 1.0 / 3, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        session.attach(view)
        return view
    }

    func updateNSView(_ view: GuestView, context: Context) {}
}
