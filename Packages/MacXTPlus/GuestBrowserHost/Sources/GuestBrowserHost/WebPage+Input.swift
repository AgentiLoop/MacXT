// The off-screen page: pictures, scrolling, mouse and keys.
// From CLEANROOM_II.md, sections 4.7–4.8.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

extension WebPage {
    // MARK: Pictures

    /// The page as WebKit photographs it, at the resolution of the Mac's screen; nil while
    /// another snapshot is being taken or on failure.
    func snapshot(_ completion: @escaping (CGImage?) -> Void) {
        guard !taking else { return completion(nil) }
        taking = true
        let settings = WKSnapshotConfiguration()
        settings.snapshotWidth = NSNumber(value: size.width)
        view.takeSnapshot(with: settings) { [weak self] image, _ in
            self?.taking = false
            completion(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }

    /// A photograph as width × height RGBX pixels on white, top row first. For any thread.
    nonisolated static func pixels(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        guard let data = context.data else { return nil }
        return Array(UnsafeRawBufferPointer(start: data, count: width * height * 4))
    }

    // MARK: Scrolling

    /// JavaScript finding what scrolls: an open in-page menu too long for its box, the
    /// document, a scrollable box under the middle of the view, else the root.
    static let scroller = """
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
        view.evaluateJavaScript("(s => { globalThis.macxtScrolls?.(s); return [s.scrollTop, s.scrollHeight, s.clientHeight]; })(\(Self.scroller))") { result, _ in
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
        guard let window = view.window else { return }
        // An event made like this is of no window, and what it gives for its place in one is its place on the screen.
        // The page's own window is on no screen: there the event says the place in the window, so that what is under it scrolls.
        let inside = inWindow(x: x, y: y), place = pane == nil ? inside : window.convertPoint(toScreen: inside)
        let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        wheel.location = CGPoint(x: place.x, y: screenTop - place.y)
        if let event = NSEvent(cgEvent: wheel) { view.scrollWheel(with: event) }
    }

    // MARK: Mouse and keys

    /// A place in the page as one in the window it is in.
    private func inWindow(x: Int, y: Int) -> NSPoint {
        let zoom = pane?.zoom ?? 1
        return view.convert(NSPoint(x: Double(x) * zoom, y: Double(y) * zoom), to: nil)
    }

    /// In the glass the page gets the Mac's keyboard focus, so that it shows its caret; from the
    /// glass only, not from a field of the Mac's own.
    private func takeFocus() {
        guard let pane, let window = pane.window, window.firstResponder === pane.superview else { return }
        window.makeFirstResponder(view)
    }

    func mouse(kind: Int, x: Int, y: Int, clicks: Int) {
        let types: [NSEvent.EventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged]
        guard types.indices.contains(kind) else { return }
        eventNumber += 1
        if kind == 1 { takeFocus() }
        guard let event = NSEvent.mouseEvent(with: types[kind], location: inWindow(x: x, y: y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (view.window ?? window).windowNumber,
                                             context: nil, eventNumber: eventNumber, clickCount: max(1, clicks),
                                             pressure: kind == 2 ? 0 : 1) else { return }
        switch kind {
        case 1: view.mouseDown(with: event)
        case 2: view.mouseUp(with: event)
        default: view.mouseDragged(with: event)
        }
    }

    /// NeXT arrow keys in the symbol set: function-key character and Mac key code.
    static let arrows: [Int: (character: Int, code: UInt16)] = [
        0xAC: (NSLeftArrowFunctionKey, 123), 0xAD: (NSUpArrowFunctionKey, 126),
        0xAE: (NSRightArrowFunctionKey, 124), 0xAF: (NSDownArrowFunctionKey, 125),
    ]

    /// Guest ASCII has no physical key code. Use the ANSI positions from HIToolbox/Events.h.
    static let printableKeys: [Int: UInt16] = {
        let keys: [(String, UInt16)] = [
            ("aA", 0), ("sS", 1), ("dD", 2), ("fF", 3), ("hH", 4), ("gG", 5),
            ("zZ", 6), ("xX", 7), ("cC", 8), ("vV", 9), ("bB", 11),
            ("qQ", 12), ("wW", 13), ("eE", 14), ("rR", 15), ("yY", 16), ("tT", 17),
            ("1!", 18), ("2@", 19), ("3#", 20), ("4$", 21), ("6^", 22), ("5%", 23),
            ("=+", 24), ("9(", 25), ("7&", 26), ("-_", 27), ("8*", 28), ("0)", 29),
            ("]}", 30), ("oO", 31), ("uU", 32), ("[{", 33), ("iI", 34), ("pP", 35),
            ("lL", 37), ("jJ", 38), ("'\"", 39), ("kK", 40), (";:", 41), ("\\|", 42),
            (",<", 43), ("/?", 44), ("nN", 45), ("mM", 46), (".>", 47), (" ", 49), ("`~", 50),
        ]
        return Dictionary(uniqueKeysWithValues: keys.flatMap { text, code in text.utf8.map { (Int($0), code) } })
    }()

    /// ASCII the guest sends that is not printable: Mac character and key code.
    static let controls: [Int: (character: Int, code: UInt16)] = [
        13: (13, 36), 3: (13, 36), 127: (0x7F, 51), 8: (0x7F, 51), 9: (9, 48), 25: (0x19, 48), 27: (27, 53),
    ]

    func key(down: Bool, set: Int, character: Int, flags: Int) {
        let modifierBits: [(Int, NSEvent.ModifierFlags)] = [(1, .shift), (2, .control), (4, .option), (8, .command)]
        let modifiers = NSEvent.ModifierFlags(modifierBits.filter { flags & $0.0 != 0 }.map(\.1))
        if set == 1 {
            guard let arrow = Self.arrows[character] else { return }
            guard let scalar = UnicodeScalar(UInt16(arrow.character)) else { return }
            send(down, String(scalar), arrow.code, modifiers.union([.function, .numericPad]))
            return
        }
        guard set == 0 else { return }
        if let control = Self.controls[character] {
            send(down, String(UnicodeScalar(UInt8(control.character))), control.code, modifiers)
        } else if let code = Self.printableKeys[character] {
            send(down, String(UnicodeScalar(UInt8(character))), code, modifiers)
        }
    }

    func send(_ down: Bool, _ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        takeFocus()
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (view.window ?? window).windowNumber,
                                           context: nil, characters: text, charactersIgnoringModifiers: text.lowercased(),
                                           isARepeat: false, keyCode: code) else { return }
        view.pass(key: event)
    }
}
