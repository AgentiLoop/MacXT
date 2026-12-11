import AppKit
import WebKit

/// A web page rendered off-screen on the Mac for the guest's WebBrowser: WebKit in a window
/// placed far outside every screen, driven by synthetic events and photographed on demand.
@MainActor
final class WebPage: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    nonisolated static let home = "https://duckduckgo.com/lite/"

    let view: WKWebView
    private(set) var nextFonts = false

    var onTitle: ((String) -> Void)?
    var onAddress: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?
    var onHistory: ((_ back: Bool, _ forward: Bool) -> Void)?
    /// The page saved a file; it goes to the guest.
    var onDownload: ((_ name: String, _ data: Data) -> Void)?
    /// The page asks for a file; the guest answers with `provideFile`.
    var onFileRequest: (() -> Void)?

    private let window: Hideaway
    private var size: (width: Int, height: Int)
    private var observations: [NSKeyValueObservation] = []
    private var taking = false
    private var eventNumber = 0
    private var fileAnswer: (([URL]?) -> Void)?
    private var downloads: [ObjectIdentifier: URL] = [:]

    // MARK: The window nobody sees

    /// Borderless, off every screen, never key or main yet claiming to be both, so WebKit
    /// keeps drawing, animating and handling keys as if the user were looking at it.
    private final class Hideaway: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    /// Window numbers of every page; their key events stop here (see `keyGuard`).
    private static var pageWindows = Set<Int>()
    /// Keys WebKit passes back up the responder chain must not reach the Mac's menus.
    private static let keyGuard: Any? = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
        let number = event.windowNumber
        let ours = MainActor.assumeIsolated { WebPage.pageWindows.contains(number) }
        return ours ? nil : event
    }

    init(width: Int, height: Int) {
        size = (width, height)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        view.appearance = NSAppearance(named: .aqua)
        window = Hideaway(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: height),
                          styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        _ = Self.keyGuard
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        window.makeFirstResponder(view)
        Self.pageWindows.insert(window.windowNumber)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)

        view.navigationDelegate = self
        view.uiDelegate = self
        installScripts()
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
        Self.pageWindows.remove(window.windowNumber)
        window.orderOut(nil)
        window.contentView = nil
    }

    func resize(width: Int, height: Int) {
        size = (width, height)
        window.setContentSize(NSSize(width: width, height: height))
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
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

    // MARK: Pictures

    /// The page as width × height RGBX pixels on white, top row first; nil while another
    /// snapshot is being taken or on failure.
    func snapshot(_ completion: @escaping ([UInt8]?) -> Void) {
        guard !taking else { return completion(nil) }
        taking = true
        let (width, height) = size
        let settings = WKSnapshotConfiguration()
        settings.snapshotWidth = NSNumber(value: width)
        view.takeSnapshot(with: settings) { [weak self] image, _ in
            self?.taking = false
            completion(image.flatMap { Self.pixels(of: $0, width: width, height: height) })
        }
    }

    private static func pixels(of image: NSImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = context.data else { return nil }
        return Array(UnsafeRawBufferPointer(start: data, count: width * height * 4))
    }

    // MARK: Scrolling

    /// JavaScript finding what scrolls: an open in-page menu too long for its box, the
    /// document, a scrollable box under the middle of the view, else the root.
    private static let scroller = """
        (() => {
          const tall = e => e && e.scrollHeight > e.clientHeight + 1;
          const menu = document.querySelector('macxt-select-list');
          if (tall(menu)) return menu;
          const root = document.scrollingElement || document.documentElement;
          if (tall(root)) return root;
          for (let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2); e; e = e.parentElement) {
            const overflow = getComputedStyle(e).overflowY;
            if ((overflow === 'auto' || overflow === 'scroll') && tall(e)) return e;
          }
          return root;
        })()
        """

    func scrollMetrics(_ completion: @escaping ((top: Int, height: Int, view: Int)?) -> Void) {
        view.evaluateJavaScript("(s => [s.scrollTop, s.scrollHeight, s.clientHeight])(\(Self.scroller))") { result, _ in
            guard let numbers = result as? [NSNumber], numbers.count == 3 else { return completion(nil) }
            completion((numbers[0].intValue, numbers[1].intValue, numbers[2].intValue))
        }
    }

    /// The guest's scroller: by lines (40 px), by pages, or to a fraction (of 65,535).
    func scroll(kind: Int, value: Int) {
        let move: String
        switch kind {
        case 0: move = "s.scrollBy({top: \(value) * 40, behavior: 'instant'})"
        case 1: move = "s.scrollBy({top: \(value) * Math.max(40, s.clientHeight - 40), behavior: 'instant'})"
        case 2: move = "s.scrollTo({top: (s.scrollHeight - s.clientHeight) * \(value) / 65535, behavior: 'instant'})"
        default: return
        }
        view.evaluateJavaScript("(s => { \(move); })(\(Self.scroller))")
    }

    /// A pixel-precise scroll wheel turned at (x, y) in the view.
    func scroll(dx: Int, dy: Int, x: Int, y: Int) {
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(clamping: -dy), wheel2: Int32(clamping: -dx), wheel3: 0) else { return }
        let frame = window.frame, screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        wheel.location = CGPoint(x: frame.minX + CGFloat(x), y: screenTop - (frame.maxY - CGFloat(y)))
        if let event = NSEvent(cgEvent: wheel) { view.scrollWheel(with: event) }
    }

    // MARK: Mouse and keys

    func mouse(kind: Int, x: Int, y: Int, clicks: Int) {
        let types: [NSEvent.EventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged]
        guard types.indices.contains(kind) else { return }
        eventNumber += 1
        guard let event = NSEvent.mouseEvent(with: types[kind], location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: eventNumber, clickCount: max(1, clicks),
                                             pressure: kind == 2 ? 0 : 1) else { return }
        switch kind {
        case 1: view.mouseDown(with: event)
        case 2: view.mouseUp(with: event)
        default: view.mouseDragged(with: event)
        }
    }

    /// NeXT arrow keys in the symbol set: function-key character, Mac key code, direction.
    private static let arrows: [Int: (character: Int, code: UInt16, dx: Int, dy: Int)] = [
        0xAC: (NSLeftArrowFunctionKey, 123, -40, 0), 0xAD: (NSUpArrowFunctionKey, 126, 0, -40),
        0xAE: (NSRightArrowFunctionKey, 124, 40, 0), 0xAF: (NSDownArrowFunctionKey, 125, 0, 40),
    ]

    /// ASCII the guest sends that is not printable: Mac character and key code.
    private static let controls: [Int: (character: Int, code: UInt16)] = [
        13: (13, 36), 3: (13, 36), 127: (0x7F, 51), 8: (0x7F, 51), 9: (9, 48), 25: (0x19, 48), 27: (27, 53),
    ]

    func key(down: Bool, set: Int, character: Int, flags: Int) {
        let modifierBits: [(Int, NSEvent.ModifierFlags)] = [(1, .shift), (2, .control), (4, .option), (8, .command)]
        let modifiers = NSEvent.ModifierFlags(modifierBits.filter { flags & $0.0 != 0 }.map(\.1))
        if set == 1 {
            guard let arrow = Self.arrows[character] else { return }
            guard let scalar = UnicodeScalar(UInt16(arrow.character)) else { return }
            let text = String(scalar)
            let arrowFlags = modifiers.union([.function, .numericPad])
            guard modifiers.isEmpty else { return send(down, text, arrow.code, arrowFlags) }
            guard down else { return }
            // In a text field the arrow moves the cursor; elsewhere it scrolls what scrolls.
            let script = """
                (() => {
                  const e = document.activeElement;
                  if (e && (e.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName))) return true;
                  \(Self.scroller).scrollBy({left: \(arrow.dx), top: \(arrow.dy), behavior: 'instant'});
                  return false;
                })()
                """
            view.evaluateJavaScript(script) { [weak self] editing, _ in
                guard (editing as? Bool) == true else { return }
                self?.send(true, text, arrow.code, arrowFlags)
                self?.send(false, text, arrow.code, arrowFlags)
            }
            return
        }
        guard set == 0 else { return }
        if let control = Self.controls[character] {
            send(down, String(UnicodeScalar(UInt8(control.character))), control.code, modifiers)
        } else if (32...126).contains(character) {
            send(down, String(UnicodeScalar(UInt8(character))), 0xFF, modifiers)
        }
    }

    private func send(_ down: Bool, _ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: text, charactersIgnoringModifiers: text.lowercased(),
                                           isARepeat: false, keyCode: code) else { return }
        if down { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }

    // MARK: Page scripts and NeXT fonts

    /// Defines `macxtSetFonts(enabled)`: with it on, every element is marked sans, serif or
    /// mono after the font it asked for (icon fonts and private-use glyphs left alone) and a
    /// style sheet puts Helvetica, Times and Courier there, unsmoothed, as on a NeXT. Child
    /// frames follow their parent.
    private static let fontMode = """
        (() => {
          if (typeof globalThis.macxtSetFonts === 'function') return;
          const mark = 'data-macxt-font';
          const sheet = document.createElement('style');
          sheet.textContent = [['sans', 'Helvetica, sans-serif'], ['serif', 'Times, serif'], ['mono', 'Courier, monospace']]
            .map(([kind, family]) => `[${mark}="${kind}"] { font-family: ${family} !important; -webkit-font-smoothing: none !important; }`)
            .join('\\n');
          const kinds = [[/icon|awesome|symbol|dingbat|material/, null], [/mono|courier|menlo|monaco|consolas|ohlfs/, 'mono'],
                         [/sans|arial|helvetica|system|roboto|inter/, 'sans'], [/serif|times|georgia|palatino|baskerville/, 'serif']];
          const privateUse = /[\\uE000-\\uF8FF]/;
          const kindOf = element => {
            const own = Array.from(element.childNodes).filter(n => n.nodeType === Node.TEXT_NODE).map(n => n.data).join('');
            if (privateUse.test(own)) return null;
            const family = getComputedStyle(element).fontFamily.toLowerCase();
            const found = kinds.find(([pattern]) => pattern.test(family));
            return found ? found[1] : 'sans';
          };
          let on = false, pending = 0;
          const tag = () => {
            const fresh = Array.from(document.querySelectorAll('*')).filter(e => e !== sheet && !e.hasAttribute(mark));
            const decided = fresh.map(e => [e, kindOf(e)]);
            for (const [element, kind] of decided) if (kind) element.setAttribute(mark, kind);
            if (!sheet.isConnected) (document.head || document.documentElement).appendChild(sheet);
          };
          const watcher = new MutationObserver(() => {
            clearTimeout(pending);
            pending = setTimeout(() => { if (on) tag(); }, 50);
          });
          const tellFrames = () => {
            for (const frame of document.querySelectorAll('iframe, frame')) frame.contentWindow?.postMessage({ macxtFonts: on }, '*');
          };
          globalThis.macxtSetFonts = enabled => {
            on = !!enabled;
            clearTimeout(pending);
            if (on) {
              tag();
              watcher.observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'style'] });
            } else {
              watcher.disconnect();
              sheet.remove();
              for (const element of document.querySelectorAll(`[${mark}]`)) element.removeAttribute(mark);
            }
            tellFrames();
          };
          addEventListener('message', event => {
            if (event.source === parent && window !== parent && typeof event.data?.macxtFonts === 'boolean') macxtSetFonts(event.data.macxtFonts);
            if (event.data?.macxtFontQuery === true)
              for (const frame of document.querySelectorAll('iframe, frame'))
                if (frame.contentWindow === event.source) event.source.postMessage({ macxtFonts: on }, '*');
          });
          if (window !== parent) parent.postMessage({ macxtFontQuery: true }, '*');
        })();
        """

    private func installScripts() {
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: WebPageScripts.selectMenus, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: Self.fontMode + "\nmacxtSetFonts(\(nextFonts));",
                                           injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    func setNextFonts(_ enabled: Bool) {
        nextFonts = enabled
        installScripts()
        view.evaluateJavaScript(Self.fontMode + "\nmacxtSetFonts(\(enabled)); true") { [weak self] _, error in
            guard let self else { return }
            if error == nil {
                self.onStatus?(enabled ? "NeXT fonts applied." : "Mac fonts restored.")
            } else if self.nextFonts == enabled {
                self.onStatus?("Could not change fonts. Reload the page and try again.")
            }
        }
    }

    // MARK: Files

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        answerFileRequest(nil)
        guard let ask = onFileRequest else { return completionHandler(nil) }
        fileAnswer = completionHandler
        ask()
    }

    private func answerFileRequest(_ urls: [URL]?) {
        let answer = fileAnswer
        fileAnswer = nil
        answer?(urls)
    }

    /// The guest's answer to a file request: its name and contents, or nil for none.
    func provideFile(name: String, data: Data?) {
        guard fileAnswer != nil else { return }
        guard let data else { return answerFileRequest(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-upload-\(UUID().uuidString)", isDirectory: true)
        let last = (name as NSString).lastPathComponent
        let file = folder.appendingPathComponent(last.isEmpty ? "file" : last)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            answerFileRequest([file])
        } catch {
            answerFileRequest(nil)
        }
    }

    // MARK: Downloads

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-download-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)
        downloads[ObjectIdentifier(download)] = file
        onStatus?("Downloading \(file.lastPathComponent)…")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let data = try? Data(contentsOf: file) { onDownload?(file.lastPathComponent, data) }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        onStatus?("Download failed: \(error.localizedDescription)")
    }

    // MARK: Navigation

    /// Links that want a new window open in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onStatus?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let failure = error as NSError
        if failure.code == NSURLErrorCancelled || failure.code == 102 { return }   // 102: frame load interrupted
        onStatus?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onStatus?("") }
}
