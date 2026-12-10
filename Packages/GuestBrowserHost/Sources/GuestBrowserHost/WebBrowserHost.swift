// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import UserModeNetwork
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
public enum WebBrowserProtocol {
    public static let port: UInt16 = 3333
}

/// One WebBrowser window of the machine: the connection's messages on one side, a
/// `WebPage` on the other.
public final class WebBrowserService: GuestService, @unchecked Sendable {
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

    public init() {}

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) { self.send = send }

    // A picture is paced by the machine's "A", sent once it shows it, not by the bytes'
    // delivery.
    public func drained() {}

    public func closed() {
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

    public func received(_ data: Data) {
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
public enum WebHostServer {
    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        let service = WebBrowserService()
        var outstanding = 0
        init(_ connection: NWConnection) { self.connection = connection }
    }

    public static func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let queue = DispatchQueue(label: "MacXT web host")
        let parameters = NWParameters.tcp
        guard let port = NWEndpoint.Port(rawValue: WebBrowserProtocol.port) else {
            print("MacXT: invalid web browser port \(WebBrowserProtocol.port)")
            exit(1)
        }
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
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
