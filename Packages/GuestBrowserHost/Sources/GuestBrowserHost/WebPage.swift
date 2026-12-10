// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import AppKit
import WebKit

/// A web page out of sight: a WebKit view in a window that is never on a screen.
@MainActor
final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    // The window never has the Mac's keyboard, but says it does: WebKit shows the text
    // cursor and reports focus to the page only in a key window.
    private final class Window: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    // WebKit hands a key the page has no use for back to the application ([NSApp
    // sendEvent:]), which looks through every menu of the Mac for its shortcut, chooses
    // the item that has it, and passes the key on to a window. The machine's keys are for
    // the page alone: an event for a page's window ends here. The Mac's own keyboard
    // never has such a window.
    private static var windowNumbers: Set<Int> = []
    private static let returnedKeys: Any? = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
        let number = event.windowNumber
        return MainActor.assumeIsolated { windowNumbers.contains(number) } ? nil : event
    }

    private let window: NSWindow
    let view: WKWebView
    private(set) var size: (width: Int, height: Int)
    private var eventNumber = 0
    private var observations: [NSKeyValueObservation] = []
    private var downloads: [ObjectIdentifier: URL] = [:]
    private var fileRequest: (([URL]?) -> Void)?
    private var snapshotting = false
    private(set) var nextFonts = false

    // Only font family and text smoothing change. Removing the stylesheet restores
    // the page's own cascade; sizes, weights, images and icon pseudo-elements stay intact.
    private static let fontMode = """
        (() => {
            let enabled = false, pending = false;
            const attribute = 'data-macxt-font', style = document.createElement('style');
            const families = {sans: 'Helvetica, sans-serif', serif: 'Times, serif', mono: 'Courier, monospace'};
            style.textContent = Object.entries(families).map(([kind, family]) =>
                '[' + attribute + '="' + kind + '"] {font-family:' + family + ' !important;-webkit-font-smoothing:none !important;}').join('');
            const update = () => {
                pending = false;
                if (!enabled || !document.documentElement) return;
                if (!style.isConnected) document.documentElement.appendChild(style);
                style.sheet.disabled = true;
                const choices = Array.from(document.querySelectorAll('*')).filter(e => e !== style).map(e => {
                    const family = getComputedStyle(e).fontFamily.toLowerCase();
                    const text = Array.from(e.childNodes).filter(n => n.nodeType === 3).map(n => n.textContent).join('');
                    if (/icon|awesome|symbol|dingbat|material/.test(family) || /[\\uE000-\\uF8FF]/.test(text)) return [e, null];
                    const kind = /monospace|courier|menlo|monaco|consolas|ohlfs/.test(family) ? 'mono'
                        : /sans|arial|helvetica|system|roboto|inter/.test(family) ? 'sans'
                        : /serif|times|georgia|palatino|baskerville/.test(family) ? 'serif' : 'sans';
                    return [e, kind];
                });
                for (const [e, kind] of choices) {
                    if (kind) e.setAttribute(attribute, kind); else e.removeAttribute(attribute);
                }
                style.sheet.disabled = false;
            };
            const observer = new MutationObserver(() => {
                if (!pending && enabled) { pending = true; setTimeout(update, 50); }
            });
            const set = value => {
                enabled = value === true;
                observer.disconnect();
                if (enabled) {
                    update();
                    observer.observe(document, {subtree:true, childList:true, characterData:true, attributes:true, attributeFilter:['class', 'style']});
                } else {
                    style.remove();
                    document.querySelectorAll('[' + attribute + ']').forEach(e => e.removeAttribute(attribute));
                }
                for (const frame of document.querySelectorAll('iframe, frame'))
                    frame.contentWindow?.postMessage({macxtFonts: enabled}, '*');
            };
            globalThis.macxtSetFonts = set;
            addEventListener('message', event => {
                if (event.source === parent && window !== parent && typeof event.data?.macxtFonts === 'boolean') set(event.data.macxtFonts);
                if (event.data?.macxtFontQuery === true) {
                    for (const frame of document.querySelectorAll('iframe, frame'))
                        if (frame.contentWindow === event.source) event.source.postMessage({macxtFonts:enabled}, '*');
                }
            });
            if (window !== parent) parent.postMessage({macxtFontQuery:true}, '*');
        })();
        """

    private func installScripts() {
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: WebPageScripts.selectMenus, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: Self.fontMode + "\nmacxtSetFonts(\(nextFonts));",
                                              injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
    }

    func setNextFonts(_ enabled: Bool) {
        nextFonts = enabled
        installScripts()
        let script = """
            if (typeof globalThis.macxtSetFonts !== 'function') {
                \(Self.fontMode)
            }
            globalThis.macxtSetFonts(\(enabled));
            """
        view.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.nextFonts == enabled else { return }
            switch result {
            case .success:
                self.onStatus?(enabled ? "NeXT fonts applied." : "Mac fonts restored.")
            case .failure:
                self.onStatus?("Could not change fonts. Reload the page and try again.")
            }
        }
    }

    /// Told of the page's title, address, status line, progress (0 to 1) and history.
    var onTitle: ((String) -> Void)?
    var onAddress: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?
    var onHistory: ((_ back: Bool, _ forward: Bool) -> Void)?
    /// A file the page had to download instead of showing.
    var onDownload: ((_ name: String, _ data: Data) -> Void)?
    /// The page asks for a file; answer with `provideFile`.
    var onFileRequest: (() -> Void)?

    static let home = "https://duckduckgo.com/lite/"

    init(width: Int, height: Int) {
        size = (width, height)
        // Far from every screen.
        window = Window(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: height), styleMask: .borderless,
                        backing: .buffered, defer: false)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        super.init()
        installScripts()
        // Pages are asked for their light form: it suits the machine's display, and
        // dark grays dither to patterns that take longer to send.
        view.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        window.makeFirstResponder(view)
        _ = Self.returnedKeys
        Self.windowNumbers.insert(window.windowNumber)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        view.navigationDelegate = self
        view.uiDelegate = self
        observations = [
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.onTitle?(view.title ?? "") } },
            view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.onAddress?(view.url?.absoluteString ?? "") } },
            view.observe(\.estimatedProgress) { [weak self] view, _ in MainActor.assumeIsolated { self?.onProgress?(view.estimatedProgress) } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.onHistory?(view.canGoBack, view.canGoForward) } },
            view.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.onHistory?(view.canGoBack, view.canGoForward) } },
        ]
    }

    func close() {
        observations = []
        fileRequest?(nil)
        fileRequest = nil
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        Self.windowNumbers.remove(window.windowNumber)
        window.orderOut(nil)
        window.contentView = nil
    }

    func resize(width: Int, height: Int) {
        size = (width, height)
        window.setContentSize(NSSize(width: width, height: height))
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    /// Turns what was typed into an address: a full one as it is, "example.com" over
    /// https, anything else a search.
    nonisolated static func address(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") || text.hasPrefix("about:") || text.hasPrefix("data:") { return URL(string: text) }
        if text.contains(" ") || !text.contains(".") {
            guard var search = URLComponents(string: "https://duckduckgo.com/lite/") else { return nil }
            search.queryItems = [URLQueryItem(name: "q", value: text)]
            return search.url
        }
        return URL(string: "https://" + text)
    }

    func go(to typed: String) {
        guard let url = Self.address(typed) else { return }
        view.load(URLRequest(url: url))
    }

    // MARK: Picture

    /// The page's picture as `size` pixels of four bytes (red, green, blue, unused), top
    /// row first; nil if it cannot be had, or while another is being taken.
    func snapshot(_ completion: @escaping ([UInt8]?) -> Void) {
        guard !snapshotting else { return completion(nil) }
        snapshotting = true
        let (width, height) = size
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: width)
        view.takeSnapshot(with: configuration) { [weak self] image, _ in
            MainActor.assumeIsolated {
                self?.snapshotting = false
                guard let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                      let data = context.data else { return completion(nil) }
                context.interpolationQuality = .high
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                completion(Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4)))
            }
        }
    }

    // MARK: Input

    /// A mouse event at `x`, `y` from the page's top left: 0 move, 1 down, 2 up, 3 drag.
    func mouse(kind: Int, x: Int, y: Int, clicks: Int) {
        let types: [NSEvent.EventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged]
        guard types.indices.contains(kind) else { return }
        eventNumber += 1
        guard let event = NSEvent.mouseEvent(with: types[kind], location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: eventNumber, clickCount: max(1, clicks), pressure: kind == 2 ? 0 : 1) else { return }
        switch kind {
        // WebKit takes no "moved" from a window the pointer is not over, but takes the
        // same event as the move of a drag.
        case 0: view.mouseDragged(with: event)
        case 1: view.mouseDown(with: event)
        case 2: view.mouseUp(with: event)
        default: view.mouseDragged(with: event)
        }
    }

    /// The part of the page that scrolls: a menu that is open (`selectMenus`) and longer
    /// than its room, else the page itself, or else the scrolling box in the middle of the
    /// view.
    private static let scroller = """
        const scroller = (() => {
            const menu = document.querySelector('macxt-select-list');
            if (menu && menu.scrollHeight > menu.clientHeight + 1) return menu;
            const root = document.scrollingElement || document.documentElement;
            if (root.scrollHeight > root.clientHeight + 1) return root;
            for (let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2); e && e !== root; e = e.parentElement) {
                const overflow = getComputedStyle(e).overflowY;
                if ((overflow === 'auto' || overflow === 'scroll') && e.scrollHeight > e.clientHeight + 1) return e;
            }
            return root;
        })();
        """

    /// Where the part that scrolls is: its top, its height and the height of its view.
    func scrollMetrics(_ completion: @escaping ((top: Int, height: Int, view: Int)?) -> Void) {
        view.evaluateJavaScript("(() => { \(Self.scroller) return [scroller.scrollTop, scroller.scrollHeight, scroller.clientHeight] })()") { result, _ in
            MainActor.assumeIsolated {
                guard let values = result as? [NSNumber], values.count == 3 else { return completion(nil) }
                completion((values[0].intValue, values[1].intValue, values[2].intValue))
            }
        }
    }

    /// The scroller: by `value` lines (kind 0) or pages (1), or to `value` 65535ths of
    /// the way down (2).
    func scroll(kind: Int, value: Int) {
        let script: String
        switch kind {
        case 0: script = "scroller.scrollBy({top: \(value) * 40, behavior: 'instant'})"
        case 1: script = "scroller.scrollBy({top: \(value) * Math.max(40, scroller.clientHeight - 40), behavior: 'instant'})"
        case 2: script = "scroller.scrollTo({top: (scroller.scrollHeight - scroller.clientHeight) * \(value) / 65535, behavior: 'instant'})"
        default: return
        }
        view.evaluateJavaScript("(() => { \(Self.scroller) \(script); return 0 })()")
    }

    /// Scrolls what is under the pointer by `dx`, `dy` pixels, down and right positive.
    func scroll(dx: Int, dy: Int, x: Int, y: Int) {
        guard let source = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0) else { return }
        // Where the pointer is, in the window's place on the (flipped) desktop.
        let frame = window.frame, top = NSScreen.screens.first?.frame.maxY ?? 0
        source.location = CGPoint(x: frame.minX + CGFloat(x), y: top - frame.maxY + CGFloat(y))
        if let event = NSEvent(cgEvent: source) { view.scrollWheel(with: event) }
    }

    /// A key of the machine's keyboard: `character` in NeXT's ASCII set (0) or its
    /// symbol set (1), where the arrow keys are; `flags` are 1 shift, 2 control,
    /// 4 alternate, 8 command.
    func key(down: Bool, set: Int, character: Int, flags: Int) {
        var modifiers: NSEvent.ModifierFlags = []
        if flags & 1 != 0 { modifiers.insert(.shift) }
        if flags & 2 != 0 { modifiers.insert(.control) }
        if flags & 4 != 0 { modifiers.insert(.option) }
        if flags & 8 != 0 { modifiers.insert(.command) }
        var text: String, code: UInt16 = 0xFF
        if set == 1 {
            // Left, up, right, down in the symbol set.
            let arrows: [Int: (Int, UInt16)] = [0xAC: (NSLeftArrowFunctionKey, 123), 0xAD: (NSUpArrowFunctionKey, 126),
                                                0xAE: (NSRightArrowFunctionKey, 124), 0xAF: (NSDownArrowFunctionKey, 125)]
            guard let arrow = arrows[character], let scalar = Unicode.Scalar(arrow.0) else { return }
            text = String(Character(scalar))
            code = arrow.1
            modifiers.insert([.function, .numericPad])
            // In a field the key moves the cursor, as the Mac's own arrow keys. Elsewhere it
            // scrolls a line at once: WebKit animates the scrolling of its arrow keys, and
            // the animation does not run in a window that is on no screen.
            if flags == 0 {
                guard down else { return }
                let line: [Int: (Int, Int)] = [0xAC: (-40, 0), 0xAD: (0, -40), 0xAE: (40, 0), 0xAF: (0, 40)]
                guard let delta = line[character] else { return }
                let script = "(() => { const e = document.activeElement; if (e && (e.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName))) return true; "
                    + "\(Self.scroller) scroller.scrollBy({left: \(delta.0), top: \(delta.1), behavior: 'instant'}); return false })()"
                let event = (text, code, modifiers)
                view.evaluateJavaScript(script) { [weak self] editing, _ in
                    MainActor.assumeIsolated {
                        guard editing as? Bool == true else { return }
                        self?.send(down: true, event.0, code: event.1, modifiers: event.2)
                        self?.send(down: false, event.0, code: event.1, modifiers: event.2)
                    }
                }
                return
            }
        } else {
            switch character {
            case 13, 3: text = "\r"; code = 36
            case 127, 8: text = "\u{7F}"; code = 51
            case 9: text = "\t"; code = 48
            case 25: text = "\u{19}"; code = 48 // back tab
            case 27: text = "\u{1B}"; code = 53
            case 32..<127: text = String(Character(Unicode.Scalar(UInt8(character))))
            default: return
            }
        }
        send(down: down, text, code: code, modifiers: modifiers)
    }

    private func send(down: Bool, _ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           characters: text, charactersIgnoringModifiers: text.lowercased(), isARepeat: false, keyCode: code) else { return }
        if down { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }

    // MARK: Files

    /// The file the page asked for, or nil for none.
    func provideFile(name: String, data: Data?) {
        guard let fileRequest else { return }
        self.fileRequest = nil
        guard let data else { return fileRequest(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-upload-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent((name as NSString).lastPathComponent.isEmpty ? "file" : (name as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
            fileRequest([url])
        } catch {
            fileRequest(nil)
        }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        fileRequest?(nil)
        guard let onFileRequest else { return completionHandler(nil) }
        fileRequest = completionHandler
        onFileRequest()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-download-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)
        downloads[ObjectIdentifier(download)] = url
        onStatus?("Downloading \(url.lastPathComponent)…")
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let data = try? Data(contentsOf: url) { onDownload?(url.lastPathComponent, data) }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let url = downloads.removeValue(forKey: ObjectIdentifier(download)) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        onStatus?("Download failed: \(error.localizedDescription)")
    }

    // A link that wants a new window opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) { onStatus?(error.localizedDescription) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
        // A download that takes a navigation's place reports it as cancelled.
        if (error as NSError).code != NSURLErrorCancelled, (error as NSError).code != 102 { onStatus?(error.localizedDescription) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { onStatus?("") }
}
