// The off-screen page: its window, its snapshots and its addresses.
// From CLEANROOM_II.md, section 4.7.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

/// A web page rendered on the Mac for the guest's WebBrowser, driven by synthetic events and
/// photographed on demand. WebKit's view is in a window placed far outside every screen, or in
/// the glass that shows the guest's screen, where the guest's window has the page.
@MainActor
final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    nonisolated static let home = "https://duckduckgo.com/lite/"

    let view: PageView
    var nextFonts = false

    var onTitle: ((String) -> Void)?
    var onAddress: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?
    var onHistory: ((_ back: Bool, _ forward: Bool) -> Void)?
    /// The page saved a file; it goes to the guest.
    var onDownload: ((_ name: String, _ data: Data) -> Void)?
    /// The page copied a text.
    var onCopy: ((String) -> Void)?
    /// The page asks for a file; the guest answers with `provideFile`.
    var onFileRequest: (() -> Void)?

    let window: Hideaway
    /// Around `view` while it is in the glass.
    private(set) var pane: PagePane?
    /// In the glass where the guest draws the page from pictures, while `view` is in its own window: the wheel is taken there.
    private(set) var wheelPane: PagePane?
    var size: (width: Int, height: Int)
    var observations: [NSKeyValueObservation] = []
    var taking = false
    var eventNumber = 0
    var fileAnswer: (([URL]?) -> Void)?
    var downloads: [ObjectIdentifier: URL] = [:]

    // MARK: The window nobody sees

    /// Never put on the screen, nor key or main, yet claiming to be all of it, so WebKit
    /// keeps drawing, animating and handling keys as if the user were looking at it.
    final class Hideaway: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var isVisible: Bool { true }
        /// The guest's pixels are what is drawn: a Retina picture made smaller would smooth again what
        /// NeXT's fonts are to have unsmoothed.
        override var backingScaleFactor: CGFloat { 1 }
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    /// Window numbers of every page; their key events stop here (see `keyGuard`).
    static var pageWindows = Set<Int>()
    /// Keys WebKit passes back up the responder chain must not reach the Mac's menus.
    static let keyGuard: Any? = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
        let number = event.windowNumber
        nonisolated(unsafe) let key = event     // monitors are called on the main thread
        let ours = MainActor.assumeIsolated { WebPage.pageWindows.contains(number) || PageView.hasPassed(key) }
        return ours ? nil : event
    }

    init(width: Int, height: Int) {
        size = (width, height)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        view = PageView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        view.appearance = NSAppearance(named: .aqua)
        window = Hideaway(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: height),
                          styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        _ = Self.keyGuard
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        Self.pageWindows.insert(window.windowNumber)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)

        view.navigationDelegate = self
        view.uiDelegate = self
        installScripts()
        configuration.userContentController.add(CopyEar(self), name: Self.copyMessage)
        observations = [
            view.observe(\.title) { [weak self] v, _ in MainActor.assumeIsolated { self?.onTitle?(v.title ?? "") } },
            view.observe(\.url) { [weak self] v, _ in MainActor.assumeIsolated { self?.onAddress?(v.url?.absoluteString ?? "") } },
            view.observe(\.estimatedProgress) { [weak self] v, _ in MainActor.assumeIsolated { self?.onProgress?(v.estimatedProgress) } },
            view.observe(\.canGoBack) { [weak self] v, _ in MainActor.assumeIsolated { self?.onHistory?(v.canGoBack, v.canGoForward) } },
            view.observe(\.canGoForward) { [weak self] v, _ in MainActor.assumeIsolated { self?.onHistory?(v.canGoBack, v.canGoForward) } },
        ]
    }

    func close() {
        observations.removeAll()
        answerFileRequest(nil)
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: Self.copyMessage)
        pane?.close()
        pane = nil
        wheelPane?.close()
        wheelPane = nil
        Self.pageWindows.remove(window.windowNumber)
        window.orderOut(nil)
        window.contentView = nil
    }

    func resize(width: Int, height: Int) {
        size = (width, height)
        window.setContentSize(NSSize(width: width, height: height))
        if let pane { return pane.arrange() }
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        wheelPane?.arrange()
    }

    /// Shows the page itself in the glass, or with no place takes it back to its own window. There the guest
    /// has pictures of it to draw; where it draws them (`drawn`) the glass takes the wheel for the page.
    func show(at place: PagePlace?, drawn: PagePlace? = nil, in glass: (any PageGlass)?) {
        if let drawn, place == nil, let glass {
            if let wheelPane {
                wheelPane.move(to: drawn)
            } else {
                let pane = PagePane(view, at: drawn, showsPage: false, pageSize: { [weak self] in self?.size ?? (0, 0) },
                                    wheel: { [weak self] in self?.scroll(dx: $0, dy: $1, x: $2, y: $3) })
                wheelPane = pane
                glass.addSubview(pane)
                pane.arrange()
            }
        } else {
            wheelPane?.close()
            wheelPane = nil
        }
        guard let place, let glass else {
            guard let pane else { return }
            pane.close()
            self.pane = nil
            view.pageZoom = 1
            window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
            window.makeFirstResponder(view)
            return
        }
        if let pane { return pane.move(to: place) }
        window.contentView = nil
        let pane = PagePane(view, at: place) { [weak self] in self?.size ?? (0, 0) }
        self.pane = pane
        glass.addSubview(pane)
        pane.arrange()
    }

    // MARK: Addresses

    /// What the guest typed as a URL: kept when it already is one, a DuckDuckGo search when
    /// it looks like words, else an https address.
    nonisolated static func address(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if text.contains("://") || text.hasPrefix("about:") || text.hasPrefix("data:") { return URL(string: text) }
        if text.contains(" ") || !text.contains(".") {
            guard var search = URLComponents(string: home) else { return nil }
            search.queryItems = [URLQueryItem(name: "q", value: text)]
            return search.url
        }
        return URL(string: "https://" + text)
    }

    func go(to typed: String) {
        if let url = Self.address(typed) { view.load(URLRequest(url: url)) }
    }
}
