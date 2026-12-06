import AppKit
import Network
import WebKit

/// The Mac's side of the web browser for the machine: a web page that WebKit renders
/// out of sight, shown in a window of the WebBrowser application in NeXTSTEP. The page's
/// picture goes to the machine as it changes, the machine's mouse and keys come back, and
/// files pass both ways. The two talk over a TCP connection to port 3333 of the gateway
/// (`UserNetwork.addService`).
///
/// Messages, each a letter and then its fields, numbers in big-endian order.
/// From the machine:
///   H  width, height (16 bits each), depth (8 bits: 2 = two-bit gray, 8 = RGB 3-3-2,
///      12 = RGBA 4-4-4-4, 16 = RGB 5-6-5, 24 = RGBA 8-8-8-8; alpha is opaque)
///   D  depth (8): the Color menu's choice, the same page in another format
///   S  width, height: the view's new size
///   U  length (16), text: go to this address, or search for these words
///   B, F, R, X  back, forward, reload, stop
///   A  the picture up to the last "e" is on the screen: the next may come
///   M  kind (8: 0 move, 1 down, 2 up, 3 drag), x, y (16), clicks (8)
///   W  dx, dy (16, signed): scroll by so many pixels
///   V  kind (8: 0 by lines, 1 by pages, 2 to a place), value (16: lines or pages,
///      signed; the place in 65535ths of the way down): the scroller
///   K  down (8), character set (8: 0 ASCII, 1 symbols), character (16), flags (16:
///      1 shift, 2 control, 4 alternate, 8 command)
///   P  name length (16), name, size (32), data: a file for the page (size $FFFFFFFF: none)
///   T  text smoothing (8): percent of WebKit's antialiasing kept, 100 all, 0 none
///   N  fonts (8): 0 Mac (page fonts), 1 NeXT-style Mac equivalents
/// To the machine:
///   b  depth (8): the answer to D; the rectangles after it are in this format
///   c  dy (16, signed): move what is shown up by dy pixels (the page scrolled down)
///   r  x, y, width, height (16), encoding (8: 0 as is, 1 run-length by pixels, or
///      for two-bit gray by bytes, 2 run-length by four pixels), length (32), data
///   e  the picture is complete for now: answer with A
///   v  top, height of the page, height of the view (32 each): for the scroller
///   t, u, s  length (16), text: the page's title, its address, a status line
///   p  percent loaded (8); n  can go back (8), can go forward (8)
///   d  name length (16), name, size (32), data: a file the page had to download
///   f  the page asks for a file: answer with P
enum WebBrowserProtocol {
    static let port: UInt16 = 3333
}

/// Turns pictures of a page into the messages that change the machine's copy into them.
struct WebFrameEncoder {
    enum Depth: UInt8 { case gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24 }

    let width: Int
    let height: Int
    let depth: Depth
    /// The bytes of one row in the machine's format.
    var rowBytes: Int { bytes(width) }
    /// The bytes of `pixels` pixels of a row (for gray, a multiple of four from its start).
    func bytes(_ pixels: Int) -> Int {
        switch depth {
        case .gray: return (pixels + 3) / 4
        case .color256: return pixels
        case .color, .thousands: return pixels * 2
        case .trueColor: return pixels * 4
        }
    }
    // What the machine shows now, in its format; nil until the first picture.
    private var shown: [UInt8]?

    init(width: Int, height: Int, depth: Depth) {
        self.width = width
        self.height = height
        self.depth = depth
    }

    // Ordered dithering keeps a still picture still: the same pixel always rounds the
    // same way, so only what the page changed is sent.
    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// The picture in the machine's format: two-bit gray, RGB332, RGBA4444,
    /// RGB565, or RGBA8888 with opaque alpha.
    /// `rgba` has `width` by `height` pixels of four bytes, top row first. `top` is how far
    /// the page is scrolled: the dithering goes with the page, so that a row scrolled
    /// elsewhere is still the same row.
    func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: rowBytes * height)
        if depth == .trueColor {
            // As it is, without dithering: only the unused byte becomes opaque alpha.
            for index in stride(from: 0, to: width * height * 4, by: 4) {
                output[index] = rgba[index]
                output[index + 1] = rgba[index + 1]
                output[index + 2] = rgba[index + 2]
                output[index + 3] = 0xFF
            }
            return output
        }
        for y in 0..<height {
            var input = y * width * 4
            let row = y * rowBytes
            for x in 0..<width {
                let threshold = Self.bayer[((y + top) & 3) << 2 | x & 3]
                let r = Int(rgba[input]), g = Int(rgba[input + 1]), b = Int(rgba[input + 2])
                input += 4
                if depth == .gray {
                    // 0–255 to 0–3: 85 to a step, the threshold spread over one step.
                    let gray = (r * 77 + g * 151 + b * 28) >> 8
                    let level = min(3, (gray * 3 + threshold * 16 + 8) / 255)
                    output[row + x >> 2] |= UInt8(level) << UInt8(6 - (x & 3) * 2)
                } else if depth == .color256 || depth == .thousands {
                    func level(_ value: Int, _ maximum: Int) -> Int {
                        min(maximum, (value * maximum + threshold * 16 + 8) / 255)
                    }
                    if depth == .color256 {
                        output[row + x] = UInt8(level(r, 7) << 5 | level(g, 7) << 2 | level(b, 3))
                    } else {
                        let pixel = level(r, 31) << 11 | level(g, 63) << 5 | level(b, 31)
                        output[row + x * 2] = UInt8(pixel >> 8)
                        output[row + x * 2 + 1] = UInt8(pixel & 0xFF)
                    }
                } else {
                    // 0–255 to 0–15: 17 to a step.
                    func nibble(_ value: Int) -> Int { min(15, (value * 15 + threshold * 16 + 8) / 255) }
                    output[row + x * 2] = UInt8(nibble(r) << 4 | nibble(g))
                    output[row + x * 2 + 1] = UInt8(nibble(b) << 4 | 0x0F)
                }
            }
        }
        return output
    }

    /// The picture with only `smoothing` percent (0–99) of its antialiasing: each color
    /// of a pixel goes the rest of the way to whichever is nearer of the darkest and the
    /// lightest of it among the pixel and its eight neighbours, so the gray edges of
    /// letters turn into their ink or their paper.
    static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        let pull = 100 - smoothing
        var output = rgba
        rgba.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { output in
                for y in 0..<height {
                    let rows = max(0, y - 1)...min(height - 1, y + 1)
                    for x in 0..<width {
                        let columns = max(0, x - 1)...min(width - 1, x + 1)
                        for channel in 0..<3 {
                            var low = 255, high = 0
                            for ny in rows {
                                for nx in columns {
                                    let value = Int(input[(ny * width + nx) * 4 + channel])
                                    low = min(low, value)
                                    high = max(high, value)
                                }
                            }
                            let index = (y * width + x) * 4 + channel, value = Int(input[index])
                            let target = value - low < high - value ? low : high
                            output[index] = UInt8(value + (target - value) * pull / 100)
                        }
                    }
                }
            }
        }
        return output
    }

    /// Run-length coding of `data` in units of `unit` bytes: a count byte below 128
    /// is followed by that many units plus one as they are, one of 128 or more by a
    /// single unit to repeat that many times minus 126.
    static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        var output: [UInt8] = []
        let count = data.count / unit, base = data.startIndex
        func same(_ a: Int, _ b: Int) -> Bool {
            for offset in 0..<unit where data[base + a * unit + offset] != data[base + b * unit + offset] { return false }
            return true
        }
        var index = 0
        while index < count {
            var run = 1
            while index + run < count, run < 129, same(index, index + run) { run += 1 }
            if run >= 2 {
                output.append(UInt8(run + 126))
                output += data[base + index * unit..<base + (index + 1) * unit]
                index += run
                continue
            }
            // Units as they are, up to the next run of three or more.
            var literal = 1
            while index + literal < count, literal < 128 {
                if index + literal + 2 < count, same(index + literal, index + literal + 1), same(index + literal, index + literal + 2) { break }
                literal += 1
            }
            output.append(UInt8(literal - 1))
            output += data[base + index * unit..<base + (index + literal) * unit]
            index += literal
        }
        return output
    }

    private static func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }

    /// The messages that turn what the machine shows into `picture` (in the machine's
    /// format), then "e"; empty when nothing changed. The picture then counts as shown.
    /// `scrolled` is how far the page moved down since the picture shown: when moving what
    /// the machine shows by that much ("c") leaves fewer rows to send, it is moved first.
    /// Changed rows go as bands of up to 48 rows, over gaps of up to 8 unchanged ones,
    /// each as narrow as its changes.
    mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8] {
        let rowBytes = rowBytes, width = width, height = height
        // Pixels are compared in units of one (gray: of a byte, which is four pixels).
        let unitBytes = depth == .gray ? 1 : bytes(1), unitPixels = depth == .gray ? 4 : 1
        // Units of one pixel and of four (gray: of a byte) for the run-length coding.
        let units: [(UInt8, Int)] = depth == .gray ? [(UInt8(1), 1)] : [(UInt8(1), bytes(1)), (UInt8(2), bytes(4))]
        var output: [UInt8] = []
        picture.withUnsafeBufferPointer { new in
            (shown ?? []).withUnsafeBufferPointer { old in
                let known = shown != nil
                /// The row of what is shown that row `y` of the picture is compared with, moved by `shift`.
                func before(_ y: Int, _ shift: Int) -> UnsafePointer<UInt8>? {
                    let row = y + shift
                    return known && row >= 0 && row < height ? old.baseAddress! + row * rowBytes : nil
                }
                func changed(_ shift: Int) -> [Bool] {
                    (0..<height).map { y in before(y, shift).map { memcmp($0, new.baseAddress! + y * rowBytes, rowBytes) != 0 } ?? true }
                }
                var shift = 0, rows = changed(0)
                if known, scrolled != 0, abs(scrolled) < height {
                    let moved = changed(scrolled)
                    if moved.filter({ $0 }).count < rows.filter({ $0 }).count { shift = scrolled; rows = moved }
                }
                if shift != 0 { output += [UInt8(ascii: "c")] + Self.word(shift & 0xFFFF) }
                var row = 0
                while row < height {
                    guard rows[row] else { row += 1; continue }
                    var end = row + 1, next = row + 1
                    while next < height, next - row < 48, next - end < 8 {
                        if rows[next] { end = next + 1 }
                        next += 1
                    }
                    // The units from the first changed to the last, over the band's rows.
                    let count = rowBytes / unitBytes
                    var left = count, right = 0
                    for y in row..<end {
                        let a = new.baseAddress! + y * rowBytes
                        guard let b = before(y, shift) else { left = 0; right = count; break }
                        var x = 0
                        while x < left, memcmp(a + x * unitBytes, b + x * unitBytes, unitBytes) == 0 { x += 1 }
                        left = x
                        x = count
                        while x > right, memcmp(a + (x - 1) * unitBytes, b + (x - 1) * unitBytes, unitBytes) == 0 { x -= 1 }
                        right = x
                    }
                    if right > left {
                        let x = left * unitPixels, pixels = min(right * unitPixels, width) - x
                        let start = left * unitBytes, length = (right - left) * unitBytes
                        var raw: [UInt8] = []
                        raw.reserveCapacity(length * (end - row))
                        for y in row..<end { raw += new[y * rowBytes + start..<y * rowBytes + start + length] }
                        // Runs of single pixels suit flat color; runs of four pixels suit what
                        // the dithering made of a color between two the machine has.
                        var encoding: UInt8 = 0, data = raw
                        for (number, unit) in units where raw.count % unit == 0 {
                            let packed = Self.runLength(raw[...], unit: unit)
                            if packed.count < data.count { data = packed; encoding = number }
                        }
                        output += [UInt8(ascii: "r")] + Self.word(x) + Self.word(row) + Self.word(pixels) + Self.word(end - row)
                        output += [encoding] + Self.word(data.count >> 16) + Self.word(data.count & 0xFFFF) + data
                    }
                    row = end
                }
            }
        }
        shown = picture
        if !output.isEmpty { output.append(UInt8(ascii: "e")) }
        return output
    }

    /// Forgets what the machine shows, so that the next picture is sent whole.
    mutating func invalidate() { shown = nil }
}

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
        controller.addUserScript(WKUserScript(source: Self.selectMenus, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: Self.fontMode + "\nmacxtSetFonts(\(nextFonts));",
                                              injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
    }

    func setNextFonts(_ enabled: Bool) {
        nextFonts = enabled
        installScripts()
        view.evaluateJavaScript("globalThis.macxtSetFonts?.(\(enabled))", in: nil, in: .defaultClient) { _ in }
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

    /// The pop-up menus of a page (`select`) as a list in the page itself. WebKit's own is
    /// a menu of the Mac, shown where the window is, which is on no screen: the machine
    /// neither sees it nor can click in it. A press on a `select` opens the list under it
    /// (over it when there is more room); a click on a row, or letting go over one after
    /// a press on the `select`, chooses it; a press elsewhere closes it. The up and down
    /// arrows choose the row before and after, the space bar opens and closes the list,
    /// Return and Escape close it. A list longer than its room scrolls, with the machine's
    /// scroller too (`scroller`).
    private static let selectMenus = """
        (() => {
            let open = null, swallowClick = false, swallowKey = null;
            const isMenu = select => select && select.tagName === 'SELECT' && !select.multiple && select.size <= 1 && !select.disabled;
            const usable = option => !option.disabled && !(option.parentElement.tagName === 'OPTGROUP' && option.parentElement.disabled);
            const close = () => { if (open) { open.list.remove(); open = null; } };
            const mark = row => {
                for (const each of open.list.children) {
                    if (!each.option) continue;
                    each.style.background = each === row ? '#1c4fb8' : 'white';
                    each.style.color = each === row ? 'white' : usable(each.option) ? 'black' : '#888';
                }
            };
            const choose = (select, index) => {
                if (select.selectedIndex === index) return;
                select.selectedIndex = index;
                select.dispatchEvent(new Event('input', {bubbles: true}));
                select.dispatchEvent(new Event('change', {bubbles: true}));
            };
            const show = select => {
                close();
                const style = getComputedStyle(select), box = select.getBoundingClientRect();
                const list = document.createElement('macxt-select-list');
                list.style.cssText = 'all:initial;position:fixed;z-index:2147483647;box-sizing:border-box;display:block;overflow-y:auto;'
                    + 'background:white;border:1px solid #555;box-shadow:2px 2px 0 rgba(0,0,0,.35);cursor:default;-webkit-user-select:none;line-height:1.3';
                list.style.fontFamily = style.fontFamily;
                list.style.fontSize = Math.max(12, Math.min(16, parseFloat(style.fontSize) || 13)) + 'px';
                let current = null;
                const add = (text, option, inGroup) => {
                    const row = document.createElement('macxt-option');
                    row.style.cssText = 'all:initial;display:block;box-sizing:border-box;white-space:nowrap;cursor:default;font:inherit;'
                        + 'padding:3px 12px 3px ' + (inGroup ? 22 : 10) + 'px;' + (option ? '' : 'font-weight:bold;color:#444');
                    row.textContent = text || '\\u00a0';
                    row.option = option;
                    list.appendChild(row);
                    if (option && option.selected) current = row;
                };
                for (const child of select.children) {
                    if (child.tagName === 'OPTGROUP') {
                        add(child.label, null, false);
                        for (const option of child.children) if (option.tagName === 'OPTION' && !option.hidden) add(option.label, option, true);
                    } else if (child.tagName === 'OPTION' && !child.hidden) {
                        add(child.label, child, false);
                    }
                }
                document.documentElement.appendChild(list);
                open = {select, list};
                mark(current);
                const wide = document.documentElement.clientWidth || innerWidth, below = innerHeight - box.bottom, above = box.top;
                list.style.minWidth = Math.min(box.width, wide) + 'px';
                const wanted = list.scrollHeight + 2, down = wanted <= below || below >= above;
                const height = Math.min(wanted, Math.max(40, (down ? below : above) - 2));
                list.style.maxHeight = height + 'px';
                list.style.top = (down ? box.bottom : Math.max(0, box.top - height)) + 'px';
                list.style.left = Math.max(0, Math.min(box.left, wide - list.offsetWidth)) + 'px';
                if (current) list.scrollTop = Math.max(0, current.offsetTop - height / 2);
            };
            const inside = event => open && open.list.contains(event.target);
            const row = event => event.target.closest('macxt-option');
            addEventListener('mousedown', event => {
                swallowClick = false;
                if (inside(event)) { event.preventDefault(); event.stopImmediatePropagation(); return; }
                const select = event.button === 0 && event.target.closest ? event.target.closest('select') : null;
                const was = open && open.select;
                close();
                if (!isMenu(select)) return;
                // Without its default, WebKit does not show its own menu.
                event.preventDefault();
                select.focus({preventScroll: true});
                if (was !== select) show(select);
            }, true);
            addEventListener('mouseup', event => {
                if (!inside(event)) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                // The page is told of no click for it: there is none in a menu of WebKit's own.
                swallowClick = true;
                setTimeout(() => { swallowClick = false; }, 0);
                const chosen = row(event), select = open.select;
                if (chosen && chosen.option && usable(chosen.option)) { close(); choose(select, chosen.option.index); }
            }, true);
            addEventListener('click', event => {
                if (swallowClick || inside(event)) { swallowClick = false; event.preventDefault(); event.stopImmediatePropagation(); }
            }, true);
            addEventListener('mouseover', event => {
                if (!inside(event)) return;
                const over = row(event);
                if (over && over.option && usable(over.option)) mark(over);
            }, true);
            addEventListener('keydown', event => {
                const select = event.target;
                swallowKey = null;
                if (!isMenu(select)) return;
                if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
                    const step = event.key === 'ArrowDown' ? 1 : -1, options = select.options;
                    let index = select.selectedIndex + step;
                    while (index >= 0 && index < options.length && !usable(options[index])) index += step;
                    if (index >= 0 && index < options.length) choose(select, index);
                    if (open) show(select);
                } else if (event.key === ' ') {
                    if (open) close(); else show(select);
                } else if ((event.key === 'Enter' || event.key === 'Escape') && open) {
                    close();
                } else {
                    return;
                }
                swallowKey = event.key;
                event.preventDefault();
            }, true);
            addEventListener('keypress', event => { if (swallowKey === event.key) event.preventDefault(); }, true);
            addEventListener('blur', event => { if (open && event.target === open.select) close(); }, true);
            addEventListener('scroll', event => { if (open && event.target !== open.list) close(); }, true);
            addEventListener('resize', close);
        })();
        """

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
            var search = URLComponents(string: "https://duckduckgo.com/lite/")!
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
                let script = "(() => { const e = document.activeElement; if (e && (e.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName))) return true; "
                    + "\(Self.scroller) scroller.scrollBy({left: \(line[character]!.0), top: \(line[character]!.1), behavior: 'instant'}); return false })()"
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

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onStatus?(error.localizedDescription) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A download that takes a navigation's place reports it as cancelled.
        if (error as NSError).code != NSURLErrorCancelled, (error as NSError).code != 102 { onStatus?(error.localizedDescription) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onStatus?("") }
}

/// One WebBrowser window of the machine: the connection's messages on one side, a
/// `WebPage` on the other.
final class WebBrowserService: GuestService, @unchecked Sendable {
    // Used on the network's queue.
    private var input: [UInt8] = []
    private var send: (@Sendable (Data) -> Void)?
    // Used on the main actor.
    @MainActor private var page: WebPage?
    @MainActor private var encoder: WebFrameEncoder?
    @MainActor private var timer: Timer?
    // True while a picture is on its way to the machine: the next waits for it.
    @MainActor private var inFlight = false
    @MainActor private var quietFrames = 0
    @MainActor private var pointer = (x: 0, y: 0)
    @MainActor private var smoothing = 100
    // A picture is being taken.
    @MainActor private var taking = false
    // Where the part that scrolls was in the picture shown, and what the scroller was told.
    @MainActor private var shownTop: Int?
    @MainActor private var toldMetrics: [Int] = []
    // A page that animates by itself gets a large picture every 1.5 seconds at most:
    // more keeps the machine busy drawing. Small changes, and anything in the 2 seconds
    // after input, go at once.
    @MainActor private var lastInput = Date.distantPast
    @MainActor private var lastLarge = Date.distantPast
    private static let large = 8192
    // While the scroller's knob is dragged the machine gets, after each picture, as long
    // again as the picture took it (0.2 seconds at most) before the next one: its one
    // processor has the network, the drawing and the knob to do.
    @MainActor private var lastKnob = Date.distantPast
    @MainActor private var sent = Date.distantPast
    @MainActor private var notBefore = Date.distantPast

    init() {}

    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) { self.send = send }

    // A picture is paced by the machine's "A", sent once it shows it, not by the bytes'
    // delivery.
    func drained() {}

    func closed() {
        send = nil
        Task { @MainActor in
            self.timer?.invalidate()
            self.timer = nil
            self.page?.close()
            self.page = nil
        }
    }

    private static func word(_ data: [UInt8], _ offset: Int) -> Int { Int(data[offset]) << 8 | Int(data[offset + 1]) }
    private static func signed(_ data: [UInt8], _ offset: Int) -> Int { Int(Int16(truncatingIfNeeded: word(data, offset))) }

    /// The length of the message at the start of `data`, or nil while it is not all
    /// there; 0 for a letter that is no message.
    static func messageLength(_ data: [UInt8]) -> Int? {
        guard let letter = data.first else { return nil }
        switch letter {
        case UInt8(ascii: "H"): return 6
        case UInt8(ascii: "S"), UInt8(ascii: "W"): return 5
        case UInt8(ascii: "B"), UInt8(ascii: "F"), UInt8(ascii: "R"), UInt8(ascii: "X"), UInt8(ascii: "A"): return 1
        case UInt8(ascii: "T"), UInt8(ascii: "D"), UInt8(ascii: "N"): return 2
        case UInt8(ascii: "V"): return 4
        case UInt8(ascii: "M"): return 7
        case UInt8(ascii: "K"): return 7
        case UInt8(ascii: "U"): return data.count >= 3 ? 3 + word(data, 1) : nil
        case UInt8(ascii: "P"):
            guard data.count >= 3 else { return nil }
            let name = word(data, 1)
            guard data.count >= 7 + name else { return nil }
            let size = word(data, 3 + name) << 16 | word(data, 5 + name)
            return 7 + name + (size == 0xFFFF_FFFF ? 0 : size)
        default: return 0
        }
    }

    func received(_ data: Data) {
        input += data
        while let length = Self.messageLength(input) {
            // A letter that is no message: the connection is not a browser's.
            guard length > 0 else { input.removeAll(); return }
            guard input.count >= length else { return }
            let message = Array(input[0..<length])
            input.removeFirst(length)
            Task { @MainActor in self.handle(message) }
        }
    }

    private func transmit(_ letter: Character, _ payload: [UInt8] = []) {
        send?(Data([letter.asciiValue ?? 0] + payload))
    }

    private func transmit(_ letter: Character, text: String) {
        // NeXTSTEP shows ASCII; what is not becomes a question mark.
        let bytes = Array(text.prefix(300).unicodeScalars.map { $0.isASCII && $0.value >= 32 ? UInt8($0.value) : UInt8(ascii: "?") })
        transmit(letter, [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes)
    }

    @MainActor private func start(width: Int, height: Int, depth: WebFrameEncoder.Depth) {
        page?.close()
        let page = WebPage(width: width, height: height)
        self.page = page
        encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        inFlight = false
        taking = false
        shownTop = nil
        toldMetrics = []
        page.onTitle = { [weak self] in self?.transmit("t", text: $0) }
        page.onAddress = { [weak self] in self?.transmit("u", text: $0) }
        page.onStatus = { [weak self] in self?.transmit("s", text: $0) }
        page.onProgress = { [weak self] in self?.transmit("p", [UInt8(max(0, min(100, $0 * 100)))]) }
        page.onHistory = { [weak self] in self?.transmit("n", [$0 ? 1 : 0, $1 ? 1 : 0]) }
        page.onFileRequest = { [weak self] in self?.transmit("f") }
        page.onDownload = { [weak self] name, data in
            let bytes = Array(name.utf8.prefix(255)), size = data.count
            self?.send?(Data([UInt8(ascii: "d"), 0, UInt8(bytes.count)] + bytes
                             + [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]) + data)
        }
        page.go(to: WebPage.home)
        timer?.invalidate()
        // Sixty times a second at most; less when the machine is slow to take a picture.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
    }

    @MainActor private func frame() {
        guard let page, !inFlight, !taking else { return }
        let now = Date()
        if now < notBefore, now.timeIntervalSince(lastKnob) < 0.3 { return }
        // A page that has not changed for a second is looked at ten times a second.
        if quietFrames > 60, quietFrames % 6 != 0 { quietFrames += 1; return }
        // A large picture held back is not looked for again before it may go.
        if now.timeIntervalSince(lastInput) > 2, now.timeIntervalSince(lastLarge) < 1.5, quietFrames < 0 { return }
        taking = true
        page.scrollMetrics { [weak self] metrics in
            guard let self, let page = self.page else { self?.taking = false; return }
            page.snapshot { [weak self] rgba in
                guard let self else { return }
                self.taking = false
                guard var rgba, var encoder = self.encoder, !self.inFlight,
                      rgba.count == encoder.width * encoder.height * 4 else { return }
                if self.smoothing < 100 {
                    rgba = WebFrameEncoder.sharpened(rgba, width: encoder.width, height: encoder.height, smoothing: self.smoothing)
                }
                let scrolled = metrics.flatMap { metrics in self.shownTop.map { metrics.top - $0 } } ?? 0
                let update = rgba.withUnsafeBufferPointer { encoder.update(to: encoder.converted($0, top: metrics?.top ?? 0), scrolled: scrolled) }
                let now = Date()
                if update.count > Self.large {
                    // Held back: what the machine shows stays as it is (quietFrames -1 marks it).
                    if now.timeIntervalSince(self.lastInput) > 2, now.timeIntervalSince(self.lastLarge) < 1.5 { self.quietFrames = -1; return }
                    self.lastLarge = now
                }
                self.encoder = encoder
                self.shownTop = metrics?.top
                // The scroller's place goes with the picture it belongs to, in one piece.
                var place: [UInt8] = []
                if let metrics, [metrics.top, metrics.height, metrics.view] != self.toldMetrics {
                    self.toldMetrics = [metrics.top, metrics.height, metrics.view]
                    place = [UInt8(ascii: "v")] + self.toldMetrics.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
                }
                guard !update.isEmpty else {
                    if !place.isEmpty { self.send?(Data(place)) }
                    self.quietFrames += 1
                    return
                }
                self.quietFrames = 0
                self.inFlight = true
                self.sent = Date()
                self.send?(Data(place + update))
            }
        }
    }

    @MainActor private func handle(_ message: [UInt8]) {
        if message[0] == UInt8(ascii: "A") {
            inFlight = false
            let now = Date()
            notBefore = now.addingTimeInterval(min(now.timeIntervalSince(sent), 0.2))
            return
        }
        quietFrames = 0
        lastInput = Date()
        switch message[0] {
        case UInt8(ascii: "H"):
            let depth = WebFrameEncoder.Depth(rawValue: message[5]) ?? .gray
            start(width: max(64, min(2048, Self.word(message, 1))), height: max(64, min(2048, Self.word(message, 3))), depth: depth)
        case UInt8(ascii: "S"):
            guard let page, let old = encoder else { return }
            let width = max(64, min(2048, Self.word(message, 1))), height = max(64, min(2048, Self.word(message, 3)))
            page.resize(width: width, height: height)
            encoder = WebFrameEncoder(width: width, height: height, depth: old.depth)
            shownTop = nil
        case UInt8(ascii: "T"):
            smoothing = min(100, Int(message[1]))
        case UInt8(ascii: "N"):
            guard message[1] <= 1 else { return }
            page?.setNextFonts(message[1] == 1)
        case UInt8(ascii: "D"):
            guard let old = encoder, let depth = WebFrameEncoder.Depth(rawValue: message[1]) else { return }
            // TCP orders this marker after any old picture already sent. Keep waiting
            // for that picture's A; a snapshot in progress uses the new encoder.
            transmit("b", [depth.rawValue])
            encoder = WebFrameEncoder(width: old.width, height: old.height, depth: depth)
            shownTop = nil
        case UInt8(ascii: "U"): page?.go(to: String(decoding: message[3...], as: UTF8.self))
        case UInt8(ascii: "B"): page?.view.goBack()
        case UInt8(ascii: "F"): page?.view.goForward()
        case UInt8(ascii: "R"): page?.view.reload()
        case UInt8(ascii: "X"): page?.view.stopLoading()
        case UInt8(ascii: "M"):
            pointer = (Self.word(message, 2), Self.word(message, 4))
            page?.mouse(kind: Int(message[1]), x: pointer.x, y: pointer.y, clicks: Int(message[6]))
        case UInt8(ascii: "W"): page?.scroll(dx: Self.signed(message, 1), dy: Self.signed(message, 3), x: pointer.x, y: pointer.y)
        case UInt8(ascii: "V"):
            if message[1] == 2 { lastKnob = Date() }
            page?.scroll(kind: Int(message[1]), value: message[1] == 2 ? Self.word(message, 2) : Self.signed(message, 2))
        case UInt8(ascii: "K"): page?.key(down: message[1] != 0, set: Int(message[2]), character: Self.word(message, 3), flags: Self.word(message, 5))
        case UInt8(ascii: "P"):
            let name = Self.word(message, 1)
            let none = message.count == 7 + name && Self.word(message, 3 + name) == 0xFFFF
            page?.provideFile(name: String(decoding: message[3..<3 + name], as: UTF8.self), data: none ? nil : Data(message[(7 + name)...]))
        default: break
        }
    }
}

/// The browser's service on a TCP port of the Mac itself instead of inside a machine's
/// network: `MacXT --web-host` runs only this. A machine whose network reaches the Mac
/// (a connection to the gateway does) can then use the WebBrowser application with a
/// MacXT that is not the one running it. Each picture counts as taken once the Mac's
/// own socket has it, which is earlier than the machine has.
@MainActor
enum WebHostServer {
    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        let service = WebBrowserService()
        var outstanding = 0
        init(_ connection: NWConnection) { self.connection = connection }
    }

    static func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let queue = DispatchQueue(label: "MacXT web host")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: WebBrowserProtocol.port)!)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            print("MacXT: port \(WebBrowserProtocol.port) is taken")
            exit(1)
        }
        listener.newConnectionHandler = { connection in
            let client = Client(connection)
            @Sendable func listen() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    if let data, !data.isEmpty { client.service.received(data) }
                    if complete || error != nil {
                        client.service.closed()
                        connection.cancel()
                    } else {
                        listen()
                    }
                }
            }
            client.service.opened(send: { data in
                queue.async {
                    client.outstanding += 1
                    connection.send(content: data, completion: .contentProcessed { _ in
                        client.outstanding -= 1
                        if client.outstanding == 0 { client.service.drained() }
                    })
                }
            }, close: { connection.cancel() })
            connection.start(queue: queue)
            listen()
        }
        listener.start(queue: queue)
        print("MacXT: serving the web browser on 127.0.0.1:\(WebBrowserProtocol.port)")
        application.run()
        exit(0)
    }
}
