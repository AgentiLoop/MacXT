// Ports of this Mac that lead to the guest: the way in, where everything else here is the way
// out. From CLEANROOM_II.md, section 4.14.
// Manual: RFC 959 (FTP), 3.2 and 4.1.2: a transfer's connection, and the PASV command's answer
//   "227 ... (h1,h2,h3,h4,p1,p2)". What is let in, and from where, is MacXT's own ([compat]).
import Foundation
import Network

/// A TCP port of this Mac whose connections go to a port of the guest's. Written "8023:23".
public struct ForwardedPort: Hashable, Codable, Sendable, CustomStringConvertible {
    public let mac: UInt16
    public let guest: UInt16

    public init?(_ text: String) {
        let ports = text.split(separator: ":", omittingEmptySubsequences: false).map { UInt16($0) }
        guard ports.count == 2, let mac = ports[0], let guest = ports[1], mac > 0, guest > 0 else { return nil }
        (self.mac, self.guest) = (mac, guest)
    }

    public var description: String { "\(mac):\(guest)" }

    /// Any number of them, separated by commas or spaces; nil if one cannot be read or a port of
    /// the Mac's comes twice.
    public static func list(_ text: String) -> [ForwardedPort]? {
        let words = text.split { $0 == "," || $0.isWhitespace }, ports = words.compactMap { ForwardedPort(String($0)) }
        return ports.count == words.count && Set(ports.map(\.mac)).count == ports.count ? ports : nil
    }

    /// What to say when `list` cannot read a text.
    public static let help = "write each port as Mac port:NeXT port, for example 8023:23, and each port of the Mac once."

    public struct Unavailable: Error, LocalizedError {
        public let port: UInt16
        let reason: String
        public var errorDescription: String? { "Port \(port) of this Mac cannot lead to the NeXT: \(reason)" }
    }
}

public extension UserNetwork {
    /// From now until `stop`, programs on this Mac, and only those, that connect to `port.mac`
    /// reach the guest. Returns when they can.
    func forward(_ port: ForwardedPort) throws {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<UInt16, NWError> = .failure(.posix(.ECANCELED))
        queue.async { [engine] in
            engine.listen(on: port.mac, for: port.guest) {
                result = $0
                answer.signal()
            }
        }
        answer.wait()
        if case .failure(let error) = result {
            throw ForwardedPort.Unavailable(port: port.mac, reason: error.localizedDescription)
        }
    }
}

extension Gateway {
    /// Joins connections made to `port` of this Mac's loopback address (0: any free one) to the
    /// guest's `guestPort`. `ready` is told once which port it is, or why there is none. With
    /// `once`, the port is for one connection. Answers what `stopListening` gives the port back by.
    @discardableResult
    func listen(on port: UInt16, for guestPort: UInt16, once: Bool = false,
                _ ready: @escaping @Sendable (Result<UInt16, NWError>) -> Void) -> ObjectIdentifier? {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        guard !stopped, let listener = try? NWListener(using: parameters) else {
            ready(.failure(.posix(.ECANCELED)))
            return nil
        }
        let id = ObjectIdentifier(listener)
        listeners[id] = listener
        nonisolated(unsafe) var asked = true
        @Sendable func answer(_ result: Result<UInt16, NWError>) {
            if asked { ready(result) }
            asked = false
        }
        openPorts.enter()
        listener.stateUpdateHandler = { [weak self, weak listener, openPorts] state in
            switch state {
            case .ready:
                answer(.success(listener?.port?.rawValue ?? port))
            case .waiting(let error), .failed(let error):
                self?.stopListening(id)
                answer(.failure(error))
            case .cancelled:
                openPorts.leave()
                answer(.failure(.posix(.ECANCELED)))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, self.listeners[id] != nil else { return connection.cancel() }
            if once { self.stopListening(id) }
            let socket = SocketPeer(connection)
            self.call(guestPort, guestPort == FTPPeer.port ? FTPPeer(socket, gateway: self) : socket)
        }
        listener.start(queue: queue)
        return id
    }

    func stopListening(_ id: ObjectIdentifier) { listeners.removeValue(forKey: id)?.cancel() }
}

/// The Mac's side of an FTP session with the guest. For each file the guest's server opens a port
/// of its own and names it in an answer, with an address nobody but the guest and the gateway
/// can reach. So a port of the Mac's is opened for that one, and is what the answer names. The
/// port is the session's: it is there for one connection, until the server names another or the
/// session ends (RFC 959, 3.2 and 3.3: a transfer's connection belongs to the control connection
/// that asked for it).
final class FTPPeer: StreamPeer, @unchecked Sendable {
    static let port: UInt16 = 21
    private static let sign = Array("227 ".utf8), longestLine = 512

    private let socket: SocketPeer
    private unowned let gateway: Gateway
    private var queue: DispatchQueue { gateway.queue }
    private typealias Done = @Sendable (Bool) -> Void

    /// The start of a line that may become such an answer.
    private var line: [UInt8] = []
    /// The port of the Mac's that stands for the one the guest's server named last.
    private var transferPort: ObjectIdentifier?
    /// What came while a port was being opened, to be sent after the answer that names it.
    private var opening = false
    private var waiting: [(data: Data?, final: Bool, done: Done)] = []

    init(_ socket: SocketPeer, gateway: Gateway) { (self.socket, self.gateway) = (socket, gateway) }

    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) { socket.open(on: queue, ready) }
    func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) { socket.read(done) }
    func drained() {}

    func close() {
        waiting = []
        giveTransferPortBack()
        socket.close()
    }

    private func giveTransferPortBack() {
        if let transferPort { gateway.stopListening(transferPort) }
        transferPort = nil
    }

    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
        guard !opening else { return waiting.append((data, final, done)) }
        let bytes = line + (data ?? Data())
        // The last line is held back while it may be the beginning of an answer that names a port.
        var start = 0
        while start < bytes.count {
            let rest = bytes[start...], end = rest.firstIndex(of: 10).map { $0 + 1 }
            if let end {
                if let port = passivePort(in: bytes[start..<end]) {
                    return open(port, before: bytes[..<start], after: Data(bytes[end...]), final, done)
                }
                start = end
            } else if rest.count < Self.longestLine, rest.starts(with: Self.sign) || Self.sign.starts(with: rest) {
                break
            } else {
                start = bytes.count
            }
        }
        if final { start = bytes.count }
        line = Array(bytes[start...])
        if start == 0, !final { return queue.async { done(true) } }
        socket.write(start == 0 ? nil : Data(bytes[..<start]), final: final, done)
    }

    private func open(_ port: UInt16, before: ArraySlice<UInt8>, after: Data, _ final: Bool, _ done: @escaping Done) {
        (opening, line) = (true, [])
        giveTransferPortBack()
        transferPort = gateway.listen(on: 0, for: port, once: true) { [weak self] result in
            guard let self else { return }
            let answer: String
            if case .success(let own) = result {
                answer = "227 Entering Passive Mode (127,0,0,1,\(own >> 8),\(own & 0xFF))\r\n"
            } else {
                answer = "425 Can't open passive connection\r\n"
            }
            self.socket.write(Data(before) + Data(answer.utf8), final: false) { _ in }
            self.opening = false
            let waiting = self.waiting
            self.waiting = []
            self.write(after, final: final, done)
            for item in waiting { self.write(item.data, final: item.final, item.done) }
        }
    }

    /// The port in the guest's answer to PASV, if `line` is one.
    private func passivePort(in line: ArraySlice<UInt8>) -> UInt16? {
        guard line.starts(with: Self.sign) else { return nil }
        // The six numbers are the last thing in the line; what is around them is up to the server.
        let numbers = line.dropFirst(4).split { !(48...57).contains($0) && $0 != 44 }.last?
            .split(separator: 44).compactMap { UInt8(String(decoding: $0, as: UTF8.self)) } ?? []
        guard numbers.count == 6, numbers[..<4].reduce(0, { $0 << 8 | UInt32($1) }) == gateway.guestAddress else { return nil }
        return UInt16(numbers[4]) << 8 | UInt16(numbers[5])
    }
}
