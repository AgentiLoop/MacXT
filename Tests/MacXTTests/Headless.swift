// Tests run on a Mac somebody is using: nothing of theirs is seen on it, takes its keyboard or its
// pointer, or changes what its user has copied.
import AppKit
import ObjectiveC
@testable import MacXTCore

/// Has a view in it as any window has, and is never put on the screen.
final class UnseenWindow: NSWindow {
    init(width: Int, height: Int, styleMask: NSWindow.StyleMask = .borderless) {
        super.init(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: height), styleMask: styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// What WebKit asks before it draws.
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func orderFrontRegardless() {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: frameRect.size), display: flag)
    }
}

/// From the first `use()` on, this process has a clipboard of its own: also WebKit, which writes to the
/// general one by itself.
enum PrivateClipboard {
    nonisolated(unsafe) fileprivate static let board = NSPasteboard.withUniqueName()
    private static let exchange: Void = {
        for (theirs, ours) in [(#selector(getter: NSPasteboard.general), #selector(getter: NSPasteboard.theRealOne)),
                               (#selector(NSPasteboard.init(name:)), #selector(NSPasteboard.ours(named:)))] {
            guard let a = class_getClassMethod(NSPasteboard.self, theirs), let b = class_getClassMethod(NSPasteboard.self, ours) else { fatalError("no \(theirs)") }
            method_exchangeImplementations(a, b)
        }
    }()
    static func use() { _ = exchange }
    /// How often the user's own has changed.
    static var realChangeCount: Int { use(); return NSPasteboard.theRealOne.changeCount }
}

extension NSPasteboard {
    /// Exchanged with `general`: called by this name it is the Mac's.
    @objc fileprivate class var theRealOne: NSPasteboard { PrivateClipboard.board }
    @objc(oursNamed:) fileprivate class func ours(named name: String) -> NSPasteboard {
        name == NSPasteboard.Name.general.rawValue ? PrivateClipboard.board : ours(named: name)
    }
}

/// A session as in the app's window, in one that is not on the screen, where no display would draw it.
@MainActor final class UnseenSession {
    let session: EmulatorSession, view: GuestView, window: UnseenWindow
    private let drawing: Task<Void, Never>

    init?(_ session: EmulatorSession) {
        guard let renderer = session.renderer else { return nil }
        PrivateClipboard.use()
        (session.soundOn, session.microphoneOn, session.askBeforeEnding) = (false, false, { _ in .anyway })
        let size = session.screenSizeChoice
        window = UnseenWindow(width: size.width, height: size.height, styleMask: [.titled])
        view = GuestView(frame: .zero, device: renderer.device)
        (view.isPaused, view.colorPixelFormat, view.delegate) = (true, .bgra8Unorm, renderer)
        renderer.onPictureAvailabilityChange = { [weak view] in view?.hasGuestPicture = $0 }
        session.attach(view)
        window.contentView = view
        self.session = session
        drawing = Task { @MainActor [weak session] in
            while !Task.isCancelled { session?.refresh(); try? await Task.sleep(for: .milliseconds(16)) }
        }
    }

    /// The display's refreshes drive it from here on, as in the app.
    func drawAsInTheApp() {
        drawing.cancel()
        (view.preferredFramesPerSecond, view.enableSetNeedsDisplay, view.isPaused) = (120, false, false)
    }

    func end() {
        drawing.cancel()
        session.windowClosed()
        window.contentView = nil
    }
}
