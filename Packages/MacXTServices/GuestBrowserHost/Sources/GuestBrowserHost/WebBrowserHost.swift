import AppKit
import Foundation
import Network
import UserModeNetwork

/// The guest's WebBrowser talks to the Mac over one TCP connection to the gateway's port
/// 3333. The guest sends single-letter commands in capitals (H hello, D depth, S size,
/// U address, B F R X navigation, A picture shown, M mouse, W wheel, V scroller, K key,
/// P file, T smoothing, N fonts); the Mac answers in lower case (b depth, c scroll,
/// r rectangle, e end of picture, v scroller, t u s title/address/status, p progress,
/// n history, d download, f file wanted). Numbers are big-endian.
public enum WebBrowserProtocol {
    public static let port: UInt16 = 3333
}

/// One guest browser window: frames messages from the guest, hands them to a `WebPage`,
/// and sends back the page's picture as it changes, paced by the guest's "A".
public final class WebBrowserService: GuestService, @unchecked Sendable {
    private let lock = NSLock()
    private var sender: (@Sendable (Data) -> Void)?
    private var input: [UInt8] = []                 // network queue only
    private let session = Session()

    public init() {}

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        lock.withLock { sender = send }
        session.service = self
    }

    public func drained() {}

    public func closed() {
        lock.withLock { sender = nil }
        let session = session
        DispatchQueue.main.async { MainActor.assumeIsolated { session.end() } }
    }

    fileprivate func transmit(_ bytes: [UInt8]) {
        let send = lock.withLock { sender }
        send?(Data(bytes))
    }

    // MARK: Framing

    /// The length of the message at the front of `data`: nil until enough is known, 0 for
    /// something that is not this protocol.
    static func messageLength(_ data: [UInt8], at start: Int = 0) -> Int? {
        guard start < data.count else { return nil }
        let letter = Character(UnicodeScalar(data[start]))
        let available = data.count - start
        func word(_ at: Int) -> Int { Int(data[start + at]) << 8 | Int(data[start + at + 1]) }
        switch letter {
        case "B", "F", "R", "X", "A": return 1
        case "T", "D", "N": return 2
        case "V": return 4
        case "S", "W": return 5
        case "H": return 6
        case "M", "K": return 7
        case "U":
            return available < 3 ? nil : 3 + word(1)
        case "P":
            guard available >= 3 else { return nil }
            let name = word(1)
            guard available >= 7 + name else { return nil }
            let size = data[start + 3 + name..<start + 7 + name].reduce(0) { $0 << 8 | Int($1) }
            return 7 + name + (size == 0xFFFF_FFFF ? 0 : size)
        default:
            return 0
        }
    }

    public func received(_ data: Data) {
        consume(data) { message in
            let session = session
            DispatchQueue.main.async { MainActor.assumeIsolated { session.handle(message) } }
        }
    }

    func consume(_ data: Data, deliver: ([UInt8]) -> Void) {
        input += data
        var consumed = 0
        defer {
            if consumed == input.count { input.removeAll() }
            else if consumed > 0 { input.removeFirst(consumed) }
        }
        while let length = Self.messageLength(input, at: consumed) {
            if length == 0 { consumed = input.count; return }   // not a browser
            guard input.count - consumed >= length else { return }
            let end = consumed + length
            let message = Array(input[consumed..<end])
            consumed = end
            deliver(message)
        }
    }
}

// MARK: - The page and its pacing (main thread)

private final class Session: @unchecked Sendable {
    weak var service: WebBrowserService?

    @MainActor private var page: WebPage?
    @MainActor private var encoder: WebFrameEncoder?
    @MainActor private var timer: Timer?
    @MainActor private var pointer = (x: 0, y: 0)
    @MainActor private var smoothing = 100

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

    nonisolated init() {}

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

        switch letter {
        case "H":
            start(width: clamped(word(1)), height: clamped(word(3)), depth: WebFrameEncoder.Depth(rawValue: m[5]) ?? .gray)
        case "S":
            guard let page, let old = encoder else { return }
            let (width, height) = (clamped(word(1)), clamped(word(3)))
            page.resize(width: width, height: height)
            encoder = WebFrameEncoder(width: width, height: height, depth: old.depth)
            shownTop = nil
        case "T":
            smoothing = min(100, Int(m[1]))
        case "N":
            if m[1] <= 1 { page?.setNextFonts(m[1] == 1) }
        case "D":
            guard let old = encoder, let depth = WebFrameEncoder.Depth(rawValue: m[1]) else { return }
            send("b", [depth.rawValue])
            encoder = WebFrameEncoder(width: old.width, height: old.height, depth: depth)
            shownTop = nil
        case "U":
            page?.go(to: String(decoding: m[3...], as: UTF8.self))
        case "B": page?.view.goBack()
        case "F": page?.view.goForward()
        case "R": page?.view.reload()
        case "X": page?.view.stopLoading()
        case "M":
            pointer = (word(2), word(4))
            page?.mouse(kind: Int(m[1]), x: pointer.x, y: pointer.y, clicks: Int(m[6]))
        case "W":
            page?.scroll(dx: signed(1), dy: signed(3), x: pointer.x, y: pointer.y)
        case "V":
            if m[1] == 2 { lastKnob = now }
            page?.scroll(kind: Int(m[1]), value: m[1] == 2 ? word(2) : signed(2))
        case "K":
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
        encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        (inFlight, taking, shownTop, toldMetrics) = (false, false, nil, nil)

        page.onTitle = { [weak self] in self?.send("t", text: $0) }
        page.onAddress = { [weak self] in self?.send("u", text: $0) }
        page.onStatus = { [weak self] in self?.send("s", text: $0) }
        page.onProgress = { [weak self] in self?.send("p", [UInt8(max(0, min(100, $0 * 100)))]) }
        page.onHistory = { [weak self] in self?.send("n", [$0 ? 1 : 0, $1 ? 1 : 0]) }
        page.onFileRequest = { [weak self] in self?.send("f") }
        page.onDownload = { [weak self] name, data in
            let title = Array(Array(name.utf8).prefix(255))
            self?.send("d", [0, UInt8(title.count)] + title + Self.long(data.count) + Array(data))
        }
        page.go(to: WebPage.home)

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
    }

    @MainActor func end() {
        timer?.invalidate()
        timer = nil
        page?.close()
        page = nil
    }

    // MARK: Pictures

    /// One tick: perhaps photograph the page and send what changed.
    @MainActor private func frame() {
        guard let page, !inFlight, !taking else { return }
        if now < notBefore && now - lastKnob < 0.3 { return }
        if quietFrames > 60 && quietFrames % 6 != 0 {       // idle: about ten a second
            quietFrames += 1
            return
        }
        if holdingBackLargeUpdate && quietFrames < 0 { return }
        taking = true
        page.scrollMetrics { [weak self] metrics in
            page.snapshot { rgba in
                MainActor.assumeIsolated { self?.photographed(rgba, metrics) }
            }
        }
    }

    /// No input for 2 s and a large update less than 1.5 s ago: large updates wait.
    @MainActor private var holdingBackLargeUpdate: Bool { now - lastInput > 2 && now - lastLarge < 1.5 }

    @MainActor private func photographed(_ picture: [UInt8]?, _ metrics: (top: Int, height: Int, view: Int)?) {
        taking = false
        guard var rgba = picture, var working = encoder, !inFlight,
              rgba.count == working.width * working.height * 4 else { return }
        if smoothing < 100 {
            rgba = WebFrameEncoder.sharpened(rgba, width: working.width, height: working.height, smoothing: smoothing)
        }
        let scrolled = metrics.flatMap { m in shownTop.map { m.top - $0 } } ?? 0
        let update = rgba.withUnsafeBufferPointer { working.update(to: working.converted($0, top: metrics?.top ?? 0), scrolled: scrolled) }
        if update.count > Self.largeUpdate {
            if holdingBackLargeUpdate { quietFrames = -1; return }   // try again later
            lastLarge = now
        }
        encoder = working
        shownTop = metrics?.top
        var scroller: [UInt8] = []
        if let m = metrics, toldMetrics != [m.top, m.height, m.view] {
            toldMetrics = [m.top, m.height, m.view]
            scroller = [UInt8(ascii: "v")] + Self.long(m.top) + Self.long(m.height) + Self.long(m.view)
        }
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

// MARK: - Stand-alone server

/// Serves the guest browser on 127.0.0.1:3333 without an emulator, for development.
@MainActor
public enum WebHostServer {
    public static func run() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard let port = NWEndpoint.Port(rawValue: WebBrowserProtocol.port) else {
            print("MacXT: invalid web browser port \(WebBrowserProtocol.port)")
            exit(1)
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        guard let listener = try? NWListener(using: parameters) else {
            print("MacXT: port \(WebBrowserProtocol.port) is taken")
            exit(1)
        }
        let queue = DispatchQueue(label: "MacXT web host")
        listener.newConnectionHandler = { connection in serve(connection, on: queue) }
        listener.start(queue: queue)
        print("MacXT: serving the web browser on 127.0.0.1:\(WebBrowserProtocol.port)")
        NSApplication.shared.run()
        exit(0)
    }

    private nonisolated static func serve(_ connection: NWConnection, on queue: DispatchQueue) {
        let service = WebBrowserService()
        final class Outstanding: @unchecked Sendable { var count = 0 }
        let outstanding = Outstanding()
        service.opened(send: { data in
            queue.async {
                outstanding.count += 1
                connection.send(content: data, completion: .contentProcessed { _ in
                    outstanding.count -= 1
                    if outstanding.count == 0 { service.drained() }
                })
            }
        }, close: { connection.cancel() })
        connection.start(queue: queue)
        @Sendable func listen() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let data, !data.isEmpty { service.received(data) }
                if complete || error != nil {
                    service.closed()
                    connection.cancel()
                } else {
                    listen()
                }
            }
        }
        listen()
    }
}
