// The guest WebBrowser's messages and their framing, and the gateway service that takes a connection.
// From CLEANROOM_II.md, sections 4.1–4.3.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import Foundation
import Network
import UserModeNetwork

/// The guest's WebBrowser talks to the Mac over one TCP connection to the gateway's port
/// 3333. The guest sends single-letter commands in capitals (H hello, D colors asked for by an older one, S size,
/// U address, B F R X navigation, A picture shown, M mouse, W wheel, V scroller, K key,
/// P file, T smoothing, N fonts, C copies are understood, L the page's place on the screen); the Mac answers in lower case (b depth, c scroll,
/// r rectangle, e end of picture, v scroller, t u s title/address/status, p progress,
/// n history, d download, f file wanted, k a text the page copied). Numbers are big-endian.
public enum WebBrowserProtocol {
    public static let port: UInt16 = 3333
}

/// One guest browser window: frames messages from the guest, hands them to a `WebPage`,
/// and sends back the page's picture as it changes, paced by the guest's "A". While the guest
/// says where the page is ("L"), the page itself is shown there in the glass, if there is one.
public final class WebBrowserService: GuestService, @unchecked Sendable {
    private let lock = NSLock()
    private var sender: (@Sendable (Data) -> Void)?
    private var input: [UInt8] = []                 // network queue only
    private let session: Session

    /// `glass` is asked for when a page is opened.
    public convenience init(glass: @escaping @MainActor @Sendable () -> (any PageGlass)? = { nil }) { self.init(home: WebPage.home, glass: glass) }

    /// `home` is the page a new window begins with.
    init(home: String, glass: @escaping @MainActor @Sendable () -> (any PageGlass)? = { nil }) { session = Session(home: home, glass: glass) }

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

    func transmit(_ bytes: [UInt8]) {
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
        case "B", "F", "R", "X", "A", "C": return 1
        case "T", "D", "N": return 2
        case "V": return 4
        case "S", "W": return 5
        case "H": return 6
        case "M", "K": return 7
        case "L":
            return available < 12 ? nil : 12 + 8 * Int(data[start + 11])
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
