import NeXTdimension
import MetalKit
import SwiftUI

import EmulatorDisplay

typealias FrameGate = EmulatorDisplay.FrameGate
typealias DisplayError = EmulatorDisplay.DisplayError

@MainActor
final class MetalDisplay: EmulatorDisplay.MetalDisplay {
    init(device: any MTLDevice) throws {
        try super.init(device: device, width: ScreenSize.standard.width, height: ScreenSize.standard.height)
    }

    func upload(_ pixels: [UInt8], screen: ScreenSize = .standard) {
        super.upload(pixels, width: screen.width, height: screen.height)
    }
}

extension ScreenSize {
    /// The sizes Window > 50% Size … 200% Size give the picture, in percent of the guest
    /// screen at one point of the Mac's display for each guest pixel.
    static let windowScales = [50, 75, 100, 125, 150, 200]

    func windowContentSize(percent: Int) -> CGSize {
        CGSize(width: width * percent / 100, height: height * percent / 100)
    }

    /// Which of `windowScales` a picture of that size has, if any.
    func windowScale(contentSize: CGSize) -> Int? {
        Self.windowScales.first {
            let size = windowContentSize(percent: $0)
            return abs(size.width - contentSize.width) < 1 && abs(size.height - contentSize.height) < 1
        }
    }
}

/// The guest's screen, keyboard and mouse. A click captures the pointer, which then moves
/// the guest's; Escape releases it. Keys go to the guest while the view has the focus.
final class GuestView: MTKView {
    var onInput: ((Emulator.Input) -> Void)?
    /// The guest screen's size: the window's content takes it, at one point a pixel, and
    /// keeps its shape when resized, so the picture fills the window.
    var screen = ScreenSize.standard { didSet { if screen != oldValue { fitWindow() } } }
    var onCaptureChange: ((Bool) -> Void)?
    private(set) var captured = false
    private var remainder = CGPoint.zero
    private var modifiers: UInt8 = 0
    // The keys the machine was told are down, by their NeXT codes.
    private var keysDown: Set<UInt8> = []
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect,
                                                         .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardTaken),
                                                   name: NSMenu.didBeginTrackingNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardTaken),
                                                   name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in // TEMP
                MainActor.assumeIsolated { // TEMP
                    FileHandle.standardError.write(Data(("WINDOW CLOSING event=\(String(describing: NSApp.currentEvent))\n" + Thread.callStackSymbols.prefix(30).joined(separator: "\n") + "\n").utf8)) } } // TEMP
            // Once the window has its toolbar. SwiftUI lets the content reach under the
            // toolbar, where the content's shape would include the toolbar.
            DispatchQueue.main.async { [weak self] in
                self?.window?.styleMask.remove(.fullSizeContentView)
                self?.fitWindow()
            }
        }
    }

    private func fitWindow() {
        guard let window else { return }
        window.contentAspectRatio = NSSize(width: screen.width, height: screen.height)
        FileHandle.standardError.write(Data("FIT before frame=\(window.frame) screen=\(String(describing: window.screen?.visibleFrame)) main=\(String(describing: NSScreen.main?.visibleFrame)) visible=\(window.isVisible) screens=\(NSScreen.screens.map(\.frame))\n".utf8)) // TEMP
        setScale(100)
        reportScale()
        FileHandle.standardError.write(Data("FIT after frame=\(window.frame)\n".utf8)) // TEMP
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { FileHandle.standardError.write(Data("FIT later frame=\(window.frame) screen=\(String(describing: window.screen?.visibleFrame))\n".utf8)) } // TEMP
    }

    /// Gives the window's content `percent` of the guest screen's size (Window > 50% Size
    /// and the others). The window's top left corner stays where it is while the rest
    /// then fits the display, and the window moves otherwise.
    func setScale(_ percent: Int) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let content = NSRect(origin: .zero, size: screen.windowContentSize(percent: percent))
        var frame = window.frameRect(forContentRect: content)
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        // A window that is on no display at all goes to the main one.
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
            frame.origin.y = max(visible.minY, min(frame.origin.y, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true)
    }

    /// True when the window at `percent` fits the display it is on.
    func fits(_ percent: Int) -> Bool {
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return false }
        let content = NSRect(origin: .zero, size: screen.windowContentSize(percent: percent))
        let frame = window.frameRect(forContentRect: content)
        return frame.width <= visible.width && frame.height <= visible.height
    }

    /// Called with the scale the picture has after each change of its size: one of
    /// `ScreenSize.windowScales`, or nil at any other size.
    var onScaleChange: ((Int?) -> Void)?

    private func reportScale() { onScaleChange?(screen.windowScale(contentSize: frame.size)) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportScale()
    }

    @objc private func windowResignedKey(_ notification: Notification) { releaseInput(); releaseKeys() }
    // A menu was opened, or another application came to the front.
    @objc private func keyboardTaken(_ notification: Notification) { releaseKeys() }


    /// NeXT key codes by macOS virtual key code, as the keyboard sends them.
    private static let keyCodes: [UInt16: UInt8] = [
        0: 0x39, 1: 0x3A, 2: 0x3B, 3: 0x3C, 4: 0x40, 5: 0x3D, 6: 0x31, 7: 0x32, 8: 0x33, 9: 0x34, 11: 0x35,
        12: 0x42, 13: 0x43, 14: 0x44, 15: 0x45, 16: 0x47, 17: 0x48, 18: 0x4A, 19: 0x4B, 20: 0x4C, 21: 0x4D,
        22: 0x4F, 23: 0x50, 24: 0x1C, 25: 0x1F, 26: 0x4E, 27: 0x1D, 28: 0x1E, 29: 0x20, 30: 0x04, 31: 0x07,
        32: 0x46, 33: 0x05, 34: 0x06, 35: 0x08, 36: 0x2A, 37: 0x2D, 38: 0x3F, 39: 0x2B, 40: 0x3E, 41: 0x2C,
        42: 0x03, 43: 0x2E, 44: 0x30, 45: 0x37, 46: 0x36, 47: 0x2F, 48: 0x41, 49: 0x38, 50: 0x26, 51: 0x1B,
        53: 0x49, 123: 0x09, 124: 0x10, 125: 0x0F, 126: 0x16,
        65: 0x0C, 67: 0x25, 69: 0x15, 75: 0x28, 76: 0x0D, 78: 0x24, 81: 0x27, 82: 0x0B, 83: 0x11, 84: 0x17,
        85: 0x14, 86: 0x12, 87: 0x18, 88: 0x13, 89: 0x21, 91: 0x22, 92: 0x23,
    ]

    /// The seven modifier bits of a NeXT keyboard record: control, left and right shift,
    /// left and right command, left and right alternate (Option). Caps Lock acts as shift.
    private static func guestModifiers(_ flags: NSEvent.ModifierFlags) -> UInt8 {
        // The low device-dependent bits of the flags name the left and right keys in this order.
        let sides = UInt8(flags.rawValue & 0x7E)
        var bits: UInt8 = flags.contains(.control) ? 0x01 : 0
        if flags.contains(.shift) { bits |= sides & 0x06 != 0 ? sides & 0x06 : 0x02 }
        if flags.contains(.capsLock) { bits |= 0x02 }
        if flags.contains(.command) { bits |= sides & 0x18 != 0 ? sides & 0x18 : 0x08 }
        if flags.contains(.option) { bits |= sides & 0x60 != 0 ? sides & 0x60 : 0x20 }
        return bits
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && captured { releaseInput(); return }
        guard !event.isARepeat, let code = Self.keyCodes[event.keyCode] else { return }
        keysDown.insert(code)
        modifiers = Self.guestModifiers(event.modifierFlags)
        onInput?(.key(code, modifiers: modifiers, down: true))
    }

    override func keyUp(with event: NSEvent) {
        guard let code = Self.keyCodes[event.keyCode] else { return }
        keysDown.remove(code)
        modifiers = Self.guestModifiers(event.modifierFlags)
        onInput?(.key(code, modifiers: modifiers, down: false))
    }

    override func flagsChanged(with event: NSEvent) {
        let next = Self.guestModifiers(event.modifierFlags)
        guard next != modifiers else { return }
        // A modifier on its own is a record with key code 0.
        onInput?(.key(0, modifiers: next, down: next & ~modifiers != 0))
        modifiers = next
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Command-Q stays the host's Quit; other Command keys go to the guest while it has
        // the focus. AppKit reports no release for them, so the key is tapped.
        guard window?.firstResponder === self, event.modifierFlags.contains(.command), event.keyCode != 12,
              let code = Self.keyCodes[event.keyCode] else { return false }
        let bits = Self.guestModifiers(event.modifierFlags)
        onInput?(.key(code, modifiers: bits, down: true))
        onInput?(.key(code, modifiers: bits, down: false))
        return true
    }

    private func move(_ event: NSEvent) {
        guard captured, bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(bounds.width / CGFloat(screen.width), bounds.height / CGFloat(screen.height))
        remainder.x += event.deltaX / scale
        remainder.y += event.deltaY / scale
        let dx = Int(remainder.x), dy = Int(remainder.y)
        remainder.x -= CGFloat(dx)
        remainder.y -= CGFloat(dy)
        if dx != 0 || dy != 0 { onInput?(.move(dx: dx, dy: dy)) }
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if !captured {
            guard window?.isKeyWindow == true, CGAssociateMouseAndMouseCursorPosition(0) == .success else { return }
            captured = true
            remainder = .zero
            NSCursor.hide()
            flagsChanged(with: event)
            onCaptureChange?(true)
            return // The capturing click is not sent to the guest.
        }
        onInput?(.button(left: true, down: true))
    }

    override func mouseUp(with event: NSEvent) { if captured { onInput?(.button(left: true, down: false)) } }
    override func rightMouseDown(with event: NSEvent) { if captured { onInput?(.button(left: false, down: true)) } }
    override func rightMouseUp(with event: NSEvent) { if captured { onInput?(.button(left: false, down: false)) } }

    func releaseInput() {
        guard captured else { return }
        captured = false
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        onInput?(.button(left: true, down: false))
        onInput?(.button(left: false, down: false))
        releaseKeys()
        onCaptureChange?(false)
    }

    /// Releases in the machine every key and modifier it was told is down. The Mac does
    /// not report a release to the view once a menu is open, another window has the
    /// keyboard or another application is in front, and the machine repeats a key that
    /// is never released for as long as it runs.
    private func releaseKeys() {
        for code in keysDown.sorted() { onInput?(.key(code, modifiers: modifiers, down: false)) }
        keysDown.removeAll()
        if modifiers != 0 { onInput?(.key(0, modifiers: 0, down: false)) }
        modifiers = 0
    }
}

struct MetalScreen: NSViewRepresentable {
    let session: EmulatorSession

    func makeNSView(context: Context) -> GuestView {
        let view = GuestView(frame: .zero, device: session.renderer?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.delegate = session.renderer
        // Driven by the display: the renderer is called at every refresh (60 a second on
        // a 60 Hz display, up to 120) and presents the guest's newest picture on vsync.
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 120
        session.attach(view)
        return view
    }

    func updateNSView(_ view: GuestView, context: Context) {}
}
