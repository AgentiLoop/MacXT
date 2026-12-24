// One guest connection: what each message does to the page, and when pictures are sent.
// From CLEANROOM_II.md, sections 4.4–4.5.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import Foundation
import UserModeNetwork

// MARK: - The page and its pacing (main thread)

/// WebKit has to be asked on the main thread, which also draws the emulator's window. Only
/// that is done there: what follows a photograph, from its pixels to the bytes for the guest,
/// is done on a queue, one picture at a time.
final class Session: @unchecked Sendable {
    weak var service: WebBrowserService?

    @MainActor private var page: WebPage?
    /// What the guest shows. A picture is worked on with a copy, which takes its place only when
    /// the picture is sent; if there is another by then (`encoders`), the work was for nothing.
    @MainActor private var encoder: WebFrameEncoder?
    @MainActor private var encoders = 0
    @MainActor private var timer: Timer?
    @MainActor private var pointer = (x: 0, y: 0)
    @MainActor private var smoothing = 100
    /// The guest knows what to do with a copied text. A WebBrowser from before would lose its place in what it is sent.
    @MainActor private var takesCopies = false
    @MainActor private var lastPress = -Double.infinity

    // Pacing, in seconds of system uptime.
    @MainActor private var inFlight = false
    @MainActor private var taking = false
    @MainActor private var notBefore = 0.0
    @MainActor private var lastSend = 0.0
    @MainActor private var lastInput = 0.0
    @MainActor private var lastKnob = -Double.infinity
    @MainActor private var lastLarge = -Double.infinity
    @MainActor private var quietFrames = 0
    @MainActor private var shownTop: Int?
    @MainActor private var toldMetrics: [Int]?

    private static let largeUpdate = 8_192
    /// So long after a click or a key a page may copy: it may have to fetch the text first.
    private static let copyTime = 10.0
    private static let longestCopy = 1 << 20

    private let home: String
    private let queue = DispatchQueue(label: "MacXT web pictures", qos: .userInitiated)
    private let glass: @MainActor @Sendable () -> (any PageGlass)?

    // While the page itself is in the glass.
    @MainActor private var place: PagePlace?
    @MainActor private var pictureIsBehind = false
    /// The colors chosen in the guest's menu, if any were.
    @MainActor private var chosenDepth: WebFrameEncoder.Depth?
    @MainActor private var nextLook = 0.0

    /// How long nothing must have happened before the guest gets a picture of a page in the glass.
    private static let settled = 0.7

    nonisolated init(home: String, glass: @escaping @MainActor @Sendable () -> (any PageGlass)?) { (self.home, self.glass) = (home, glass) }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Sending

    private func send(_ letter: Character, _ bytes: [UInt8] = []) {
        guard let code = letter.asciiValue else { return }
        service?.transmit([code] + bytes)
    }

    private static func word(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    private static func long(_ v: Int) -> [UInt8] { word(v >> 16) + word(v) }

    /// Text the guest can show: ASCII only, at most 300 characters.
    private func send(_ letter: Character, text: String) {
        let bytes = text.unicodeScalars.prefix(300).map { $0.isASCII && $0.value >= 32 ? UInt8($0.value) : UInt8(ascii: "?") }
        send(letter, Self.word(bytes.count) + bytes)
    }

    // MARK: Messages

    @MainActor func handle(_ m: [UInt8]) {
        let letter = Character(UnicodeScalar(m[0]))
        func word(_ at: Int) -> Int { Int(m[at]) << 8 | Int(m[at + 1]) }
        func signed(_ at: Int) -> Int { Int(Int16(bitPattern: UInt16(word(at)))) }
        func clamped(_ v: Int) -> Int { min(2048, max(64, v)) }

        if letter == "A" {
            inFlight = false
            notBefore = now + min(now - lastSend, 0.2)
            return
        }
        quietFrames = 0
        lastInput = now
        pictureIsBehind = true

        switch letter {
        case "H":
            start(width: clamped(word(1)), height: clamped(word(3)), depth: WebFrameEncoder.Depth(rawValue: m[5]) ?? .gray)
        case "S":
            guard let page, let old = encoder else { return }
            let (width, height) = (clamped(word(1)), clamped(word(3)))
            page.resize(width: width, height: height)
            begin(WebFrameEncoder(width: width, height: height, depth: old.depth))
        case "T":
            smoothing = min(100, Int(m[1]))
            showPage()
        case "N":
            guard m[1] <= 1 else { return }
            page?.setNextFonts(m[1] == 1)
            showPage()
        case "D":
            guard let old = encoder, let depth = WebFrameEncoder.Depth(rawValue: m[1]) else { return }
            send("b", [depth.rawValue])
            chosenDepth = depth
            showPage()
            begin(WebFrameEncoder(width: old.width, height: old.height, depth: depth))
        case "U":
            page?.go(to: String(decoding: m[3...], as: UTF8.self))
        case "B": page?.view.goBack()
        case "F": page?.view.goForward()
        case "R": page?.view.reload()
        case "X": page?.view.stopLoading()
        case "M":
            pointer = (word(2), word(4))
            if m[1] == 1 || m[1] == 2 { lastPress = now }
            page?.mouse(kind: Int(m[1]), x: pointer.x, y: pointer.y, clicks: Int(m[6]))
        case "W":
            page?.scroll(dx: signed(1), dy: signed(3), x: pointer.x, y: pointer.y)
        case "L":
            place = PagePlace(m)
            showPage()
        case "V":
            if m[1] == 2 { lastKnob = now }
            page?.scroll(kind: Int(m[1]), value: m[1] == 2 ? word(2) : signed(2))
        case "C":
            takesCopies = true
        case "K":
            lastPress = now
            if m[2] == 0, word(3) == 0x63, word(5) & 8 != 0 {        // Command-c
                if m[1] != 0 { page?.copySelection() }
                return
            }
            page?.key(down: m[1] != 0, set: Int(m[2]), character: word(3), flags: word(5))
        case "P":
            let length = word(1)
            let sizeHigh = word(3 + length)
            let none = m.count == 7 + length && sizeHigh == 0xFFFF
            page?.provideFile(name: String(decoding: m[3..<3 + length], as: UTF8.self), data: none ? nil : Data(m[(7 + length)...]))
        default:
            break
        }
    }

    @MainActor private func start(width: Int, height: Int, depth: WebFrameEncoder.Depth) {
        page?.close()
        let page = WebPage(width: width, height: height)
        self.page = page
        begin(WebFrameEncoder(width: width, height: height, depth: depth))
        (inFlight, toldMetrics, chosenDepth) = (false, nil, nil)

        page.onTitle = { [weak self] in self?.send("t", text: $0) }
        page.onAddress = { [weak self] in self?.send("u", text: $0) }
        page.onStatus = { [weak self] in self?.send("s", text: $0) }
        page.onProgress = { [weak self] in
            self?.pictureIsBehind = true
            self?.send("p", [UInt8(max(0, min(100, $0 * 100)))])
        }
        page.onHistory = { [weak self] in self?.send("n", [$0 ? 1 : 0, $1 ? 1 : 0]) }
        page.onCopy = { [weak self] in self?.copied($0) }
        page.onFileRequest = { [weak self] in self?.send("f") }
        page.onDownload = { [weak self] name, data in
            let title = Array(Array(name.utf8).prefix(255))
            self?.send("d", [0, UInt8(title.count)] + title + Self.long(data.count) + Array(data))
        }
        showPage()
        page.go(to: home)

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
    }

    /// The page itself is in the glass if it looks as asked for: with the Mac's fonts and smoothing, and
    /// all the colors the guest's screen has. Anything less is for pictures to show, where the glass still
    /// takes the wheel for the page.
    @MainActor private func showPage() {
        guard let page else { return }
        let allColors = chosenDepth.map { $0 == (place?.deep == true ? .trueColor : .color) } ?? true
        let asOnTheMac = allColors && smoothing == 100 && !page.nextFonts
        page.show(at: asOnTheMac ? place : nil, drawn: asOnTheMac ? nil : place, in: glass())
    }

    /// From here on the guest shows nothing, and a picture being made is not wanted any more.
    @MainActor private func begin(_ new: WebFrameEncoder?) {
        encoder = new
        encoders += 1
        (taking, shownTop) = (false, nil)
    }

    /// Message "k", for the guest's pasteboard, if the user can have meant it.
    @MainActor private func copied(_ text: String) {
        guard takesCopies, now - lastPress < Self.copyTime else { return }
        let bytes = WebPage.pasteboardBytes(text)
        guard !bytes.isEmpty else { return }
        guard bytes.count <= Self.longestCopy else { return send("s", text: "Too much to copy.") }
        send("k", Self.long(bytes.count) + bytes)
    }

    @MainActor func end() {
        timer?.invalidate()
        timer = nil
        page?.close()
        page = nil
        begin(nil)
    }

    // MARK: Pictures

    /// One tick: perhaps photograph the page and send what changed.
    @MainActor private func frame() {
        guard let page, !inFlight, !taking else { return }
        if let pane = page.pane { return look(at: page, in: pane) }
        // The wheel turned in the glass is input as the guest's own is.
        if let turned = page.wheelPane?.lastScroll, turned > lastInput { (lastInput, quietFrames) = (turned, 0) }
        if now < notBefore && now - lastKnob < 0.3 { return }
        if quietFrames > 60 && quietFrames % 6 != 0 {       // idle: about ten a second
            quietFrames += 1
            return
        }
        if holdingBackLargeUpdate && quietFrames < 0 { return }
        taking = true
        let number = encoders
        page.scrollMetrics { [weak self] metrics in
            page.snapshot { image in
                MainActor.assumeIsolated { self?.develop(image, metrics, for: number) }
            }
        }
    }

    typealias Metrics = (top: Int, height: Int, view: Int)

    /// The page itself is in the glass: the guest is told where it is scrolled to, and gets a
    /// picture only once things have settled. That one is seen where the page is not, as when a
    /// window that was in front has just moved away.
    @MainActor private func look(at page: WebPage, in pane: PagePane) {
        guard now >= nextLook else { return }
        nextLook = now + 0.1
        if pane.lastScroll > lastInput { (lastInput, pictureIsBehind) = (pane.lastScroll, true) }
        let wantsPicture = pictureIsBehind && (pane.isLifted || now - lastInput > Self.settled)
        taking = true
        let number = encoders
        page.scrollMetrics { [weak self] metrics in
            guard let self, number == encoders else { return }
            guard wantsPicture else {
                taking = false
                let scroller = scroller(metrics)
                if !scroller.isEmpty { service?.transmit(scroller) }
                return
            }
            pictureIsBehind = false
            page.snapshot { image in
                MainActor.assumeIsolated { self.develop(image, metrics, for: number) }
            }
        }
    }

    /// Message "v", if the scroller has to change.
    @MainActor private func scroller(_ metrics: Metrics?) -> [UInt8] {
        guard let m = metrics, toldMetrics != [m.top, m.height, m.view] else { return [] }
        toldMetrics = [m.top, m.height, m.view]
        return [UInt8(ascii: "v")] + Self.long(m.top) + Self.long(m.height) + Self.long(m.view)
    }

    /// No input for 2 s and a large update less than 1.5 s ago: large updates wait.
    @MainActor private var holdingBackLargeUpdate: Bool { now - lastInput > 2 && now - lastLarge < 1.5 }

    /// Has the photograph made into an update for the guest, on the queue.
    @MainActor private func develop(_ image: CGImage?, _ metrics: Metrics?, for number: Int) {
        guard number == encoders else { return }
        guard let image, let encoder, !inFlight else { taking = false; return }
        let smoothing = smoothing, scrolled = metrics.flatMap { m in shownTop.map { m.top - $0 } } ?? 0
        queue.async { [weak self] in
            var working = encoder
            let update = WebPage.pixels(of: image, width: encoder.width, height: encoder.height).map {
                working.update(to: .init(pixels: $0, top: metrics?.top ?? 0, smoothing: smoothing), scrolled: scrolled)
            }
            DispatchQueue.main.async { [working] in
                MainActor.assumeIsolated { self?.developed(update, by: working, metrics, for: number) }
            }
        }
    }

    @MainActor private func developed(_ update: [UInt8]?, by working: WebFrameEncoder, _ metrics: Metrics?, for number: Int) {
        guard number == encoders else { return }
        taking = false
        guard let update, !inFlight else { return }
        if update.count > Self.largeUpdate {
            if holdingBackLargeUpdate { (quietFrames, pictureIsBehind) = (-1, true); return }   // try again later
            lastLarge = now
        }
        encoder = working
        shownTop = metrics?.top
        let scroller = scroller(metrics)
        if update.isEmpty {
            if !scroller.isEmpty { service?.transmit(scroller) }
            quietFrames += 1
        } else {
            quietFrames = 0
            inFlight = true
            lastSend = now
            service?.transmit(scroller + update)
        }
    }
}
