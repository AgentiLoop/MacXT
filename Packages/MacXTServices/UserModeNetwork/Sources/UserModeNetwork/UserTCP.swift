import Foundation
import Network

// MARK: - The other end of a guest connection

/// Whatever a guest TCP connection is joined to: a host socket or an in-process service.
/// Every callback arrives on the network's queue.
protocol StreamPeer: AnyObject {
    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void)
    /// Sends bytes on; `final` ends the stream after them. `done` reports success.
    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void)
    /// The next bytes for the guest, whether the stream has ended, and whether it failed.
    func read(_ done: @escaping @Sendable (_ data: Data?, _ complete: Bool, _ failed: Bool) -> Void)
    func drained()
    func close()
}

/// A real TCP connection made from the host on the guest's behalf.
private final class SocketPeer: StreamPeer, @unchecked Sendable {
    private let connection: NWConnection

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 30
        connection = NWConnection(host: host, port: port, using: NWParameters(tls: nil, tcp: tcp))
    }

    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready(true)
            case .failed, .waiting: ready(false)      // a refused connection waits
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
        connection.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: final,
                        completion: .contentProcessed { done($0 == nil) })
    }

    func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            done(data, complete, error != nil)
        }
    }

    func drained() {}

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// A `GuestService` living in this process, behind a gateway port.
private final class ServicePeer: StreamPeer, @unchecked Sendable {
    private let service: any GuestService
    private var queue: DispatchQueue?
    private var outgoing = Data()
    private var ended = false            // the service has said all it will say
    private var shut = false             // the service has been told the connection is over
    private var pendingRead: (@Sendable (Data?, Bool, Bool) -> Void)?

    init(_ service: any GuestService) { self.service = service }

    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
        self.queue = queue
        let me = Unretained(self)
        service.opened(send: { data in queue.async { me.peer?.deliver(data, last: false) } },
                       close: { queue.async { me.peer?.deliver(nil, last: true) } })
        queue.async { ready(true) }
    }

    /// Lets the service's callbacks outlive the connection without keeping it alive.
    private struct Unretained: @unchecked Sendable {
        weak var peer: ServicePeer?
        init(_ peer: ServicePeer) { self.peer = peer }
    }

    private func deliver(_ data: Data?, last: Bool) {
        guard !shut, !ended else { return }
        if let data { outgoing.append(data) }
        ended = last
        if pendingRead != nil, !outgoing.isEmpty || ended { handOver() }
    }

    private func handOver() {
        guard let reader = pendingRead else { return }
        let data = outgoing
        pendingRead = nil
        outgoing = Data()
        reader(data, ended, false)
    }

    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
        if let data, !data.isEmpty { service.received(data) }
        if final {
            shut = true
            service.closed()
            ended = true
            if let reader = pendingRead {
                pendingRead = nil
                reader(nil, true, false)
            }
        }
        queue?.async { done(true) }
    }

    func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) {
        pendingRead = done
        if !outgoing.isEmpty || ended { handOver() }
    }

    func drained() {
        if !shut { service.drained() }
    }

    func close() {
        pendingRead = nil
        guard !shut else { return }
        shut = true
        service.closed()
    }
}

// MARK: - TCP

/// The guest's TCP, terminated at the gateway: each guest connection becomes a `Flow` that
/// speaks TCP to the guest and plain byte streams to its peer.
final class UserTCP: @unchecked Sendable {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let fin = Flags(rawValue: 0x01)
        static let syn = Flags(rawValue: 0x02)
        static let rst = Flags(rawValue: 0x04)
        static let psh = Flags(rawValue: 0x08)
        static let ack = Flags(rawValue: 0x10)
    }

    typealias Key = UserNetwork.FlowKey
    unowned let network: UserNetwork
    fileprivate var flows: [Key: Flow] = [:]

    init(network: UserNetwork) { self.network = network }

    func stop() {
        let all = flows.values
        flows.removeAll()
        all.forEach { $0.abandon() }
    }

    func tick(_ now: DispatchTime) {
        for flow in Array(flows.values) where flow.deadline.map({ now >= $0 }) == true { flow.timedOut() }
    }

    /// One segment to the guest. Sequence numbers are the flow's; the window is whatever is offered.
    fileprivate func send(_ key: Key, sequence: UInt32, acknowledgement: UInt32, flags: Flags, window: Int,
                          options: [UInt8] = [], _ payload: ArraySlice<UInt8> = []) {
        var segment = UserNetwork.bytes(key.port) + UserNetwork.bytes(key.guestPort)
        segment += UserNetwork.bytes(sequence) + UserNetwork.bytes(acknowledgement)
        segment += [UInt8((5 + options.count / 4) << 4), flags.rawValue]
        segment += UserNetwork.bytes(UInt16(clamping: window)) + [0, 0, 0, 0] + options + payload
        let sum = UserNetwork.checksum(segment, sum: UserNetwork.pseudoSum(key.address, network.guestAddress, 6, segment.count))
        segment[16] = UInt8(sum >> 8)
        segment[17] = UInt8(sum & 0xFF)
        network.emitIP(6, from: key.address, segment)
    }

    /// A segment from the guest, addressed to `destination`.
    func input(_ segment: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard segment.count >= 20 else { return }
        let header = Array(segment.prefix(20))
        let headerBytes = Int(header[12] >> 4) * 4
        guard headerBytes >= 20, headerBytes <= segment.count else { return }
        let key = Key(guestPort: UserNetwork.word(segment, 0), address: destination, port: UserNetwork.word(segment, 2))
        let sequence = UserNetwork.long(segment, 4), acknowledgement = UserNetwork.long(segment, 8)
        let flags = Flags(rawValue: header[13]), window = UserNetwork.word(segment, 14)
        let payload = segment.dropFirst(headerBytes)
        let opening = flags.contains(.syn) && !flags.contains(.ack)

        if let flow = flows[key] {
            guard opening, flow.state == .established || flow.state == .closed else {
                return flow.input(sequence: sequence, acknowledgement: acknowledgement, flags: flags, window: window, payload)
            }
            flow.close(reset: false)        // the guest has started over on the same ports
        }
        guard !flags.contains(.rst) else { return }
        guard opening, let peer = peer(for: key) else {
            if flags.contains(.ack) {
                send(key, sequence: acknowledgement, acknowledgement: 0, flags: .rst, window: 0)
            } else {
                let consumed = UInt32(payload.count) + (flags.isDisjoint(with: [.syn, .fin]) ? 0 : 1)
                send(key, sequence: 0, acknowledgement: sequence &+ consumed, flags: [.rst, .ack], window: 0)
            }
            return
        }
        let options = segment.dropFirst(20).prefix(headerBytes - 20)
        let flow = Flow(owner: self, key: key, peer: peer, guestSequence: sequence,
                        segmentSize: min(max(Self.maximumSegmentSize(in: Array(options)) ?? 536, 64), 1460),
                        window: Int(window))
        flows[key] = flow
        flow.connect()
    }

    private func peer(for key: Key) -> (any StreamPeer)? {
        if key.address == UserNetwork.gateway, let make = network.services[key.port] { return ServicePeer(make()) }
        guard let host = network.host(for: key.address), let port = NWEndpoint.Port(rawValue: key.port) else { return nil }
        return SocketPeer(host: host, port: port)
    }

    /// The MSS option, if the guest sent one.
    private static func maximumSegmentSize(in options: [UInt8]) -> Int? {
        var at = 0, found: Int?
        while at < options.count {
            switch options[at] {
            case 0: return found
            case 1: at += 1; continue
            case 2 where at + 3 < options.count: found = Int(options[at + 2]) << 8 | Int(options[at + 3])
            default: break
            }
            at += max(2, at + 1 < options.count ? Int(options[at + 1]) : 0)
        }
        return found
    }

    // MARK: NetInfo over TCP

    /// Answers RPC records arriving on the NetInfo ports.
    final class NetInfoConnection: GuestService {
        private let server: NetInfoServer
        private var pending: [UInt8] = []
        private var send: (@Sendable (Data) -> Void)?

        init(_ server: NetInfoServer) { self.server = server }

        func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) { self.send = send }

        func received(_ data: Data) {
            pending += data
            let answers = server.replies(in: &pending)
            if !answers.isEmpty { send?(Data(answers)) }
        }

        func drained() {}
        func closed() { send = nil }
    }
}

// MARK: - One connection

/// The guest-facing TCP state of one connection. Sequence arithmetic is modulo 2^32.
fileprivate final class Flow: @unchecked Sendable {
    enum State { case connecting, opening, established, closed }
    typealias Flags = UserTCP.Flags

    private unowned let owner: UserTCP
    let key: UserTCP.Key
    private let peer: any StreamPeer
    private let initialSequence = UInt32.random(in: 0...UInt32.max)
    private let segmentSize: Int
    private(set) var state = State.connecting
    private(set) var deadline: DispatchTime?

    // Guest → host
    private var receiveNext: UInt32
    private var guestFinished = false
    private var writesInFlight = 0
    private var windowAdvertised = 65_535
    // Host → guest
    private var outgoing: ArraySlice<UInt8> = []
    private var sendUnacknowledged: UInt32
    private var sendNext: UInt32
    private var sendHighest: UInt32
    private var guestWindow: Int
    private var hostFinished = false
    private var finSent = false
    private var finAcknowledged = false
    private var reading = false
    // Recovery
    private var interval = Flow.firstInterval
    private var retransmissions = 0
    private var duplicates = 0

    private static let firstInterval = 0.5, longestInterval = 8.0, mostRetransmissions = 40
    private static let readLimit = 128 << 10

    init(owner: UserTCP, key: UserTCP.Key, peer: any StreamPeer, guestSequence: UInt32, segmentSize: Int, window: Int) {
        self.owner = owner
        self.key = key
        self.peer = peer
        self.segmentSize = segmentSize
        guestWindow = window
        receiveNext = guestSequence &+ 1
        sendUnacknowledged = initialSequence &+ 1
        sendNext = sendUnacknowledged
        sendHighest = sendUnacknowledged
    }

    private var offeredWindow: Int { max(0, 65_535 - writesInFlight) }
    private var network: UserNetwork { owner.network }

    private func emit(_ sequence: UInt32, _ flags: Flags, options: [UInt8] = [], _ payload: ArraySlice<UInt8> = []) {
        windowAdvertised = offeredWindow
        owner.send(key, sequence: sequence, acknowledgement: receiveNext, flags: flags, window: windowAdvertised,
                   options: options, payload)
    }

    private func acknowledgeGuest() { emit(sendNext, .ack) }

    private func offerConnection() {
        emit(initialSequence, [.syn, .ack], options: [2, 4] + UserNetwork.bytes(UInt16(1460)))
    }

    private func armTimer() { deadline = .now() + interval }

    // MARK: Opening

    func connect() {
        state = .connecting
        peer.open(on: network.queue) { [weak self] ready in self?.peerReady(ready) }
    }

    private func peerReady(_ ready: Bool) {
        guard state != .closed else { return }
        if ready {
            guard state == .connecting else { return }
            state = .opening
            offerConnection()
            armTimer()
        } else if !hostFinished {
            if guestFinished && state == .established {
                hostFinished = true
                pump()
            } else {
                close(reset: true)
            }
        }
    }

    // MARK: Segments from the guest

    func input(sequence: UInt32, acknowledgement: UInt32, flags: Flags, window: UInt16, _ payload: ArraySlice<UInt8>) {
        if flags.contains(.rst) { return close(reset: false) }
        switch state {
        case .connecting, .closed:
            return
        case .opening:
            if flags.contains(.syn) { return offerConnection() }
            guard flags.contains(.ack), acknowledgement == initialSequence &+ 1 else { return }
            state = .established
            (sendUnacknowledged, sendNext, sendHighest) = (acknowledgement, acknowledgement, acknowledgement)
            deadline = nil
            retransmissions = 0
        case .established:
            break
        }

        let fin = flags.contains(.fin)
        if flags.contains(.ack) {
            acknowledged(acknowledgement, window: Int(window), plain: payload.isEmpty && !fin)
        }
        if state == .established {
            if sequence == receiveNext {
                if !payload.isEmpty && !guestFinished {
                    receiveNext &+= UInt32(payload.count)
                    forward(Data(payload), final: false)
                }
                if fin && !guestFinished {
                    guestFinished = true
                    receiveNext &+= 1
                    forward(nil, final: true)
                }
                if !payload.isEmpty || fin { acknowledgeGuest() }
            } else if !payload.isEmpty || fin {
                acknowledgeGuest()          // out of order: say where we are
            }
        }
        finishIfDone()
    }

    private func forward(_ data: Data?, final: Bool) {
        let weight = max(data?.count ?? 0, 1)
        writesInFlight += weight
        peer.write(data, final: final) { [weak self] ok in self?.forwarded(weight, ok) }
    }

    private func forwarded(_ weight: Int, _ ok: Bool) {
        guard state != .closed else { return }
        writesInFlight -= weight
        if !ok && !hostFinished { return close(reset: true) }
        if windowAdvertised < segmentSize && offeredWindow >= segmentSize { acknowledgeGuest() }
        finishIfDone()
    }

    // MARK: Sending to the guest

    private static func ahead(_ a: UInt32, of b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

    private func acknowledged(_ acknowledgement: UInt32, window: Int, plain: Bool) {
        var newly = Self.ahead(acknowledgement, of: sendUnacknowledged)
        if newly > 0 && Self.ahead(acknowledgement, of: sendHighest) <= 0 {
            if hostFinished && newly == outgoing.count + 1 {
                finSent = true
                finAcknowledged = true
                newly -= 1
            }
            // Advancing the slice avoids shifting every outstanding byte on each ACK.
            outgoing.removeFirst(min(newly, outgoing.count))
            if outgoing.isEmpty {
                outgoing = []
            } else if outgoing.startIndex >= Self.readLimit / 2 && outgoing.startIndex >= outgoing.count {
                outgoing = Array(outgoing)[...]
            }
            sendUnacknowledged = acknowledgement
            if Self.ahead(acknowledgement, of: sendNext) > 0 { sendNext = acknowledgement }
            duplicates = 0
            retransmissions = 0
            interval = Self.firstInterval
            deadline = nil
            if outgoing.isEmpty && !hostFinished { peer.drained() }
        } else if newly == 0 && plain && sendNext != sendUnacknowledged && window == guestWindow {
            duplicates += 1
            if duplicates == 3 { resend() }      // fast retransmit
        }
        guestWindow = window
        pump()
    }

    private func pump(probing: Bool = false) {
        guard state == .established else { return }
        var offset = Self.ahead(sendNext, of: sendUnacknowledged)
        while offset < outgoing.count {
            let room = max(guestWindow, probing ? 1 : 0) - offset
            guard room > 0 else { break }
            let count = min(segmentSize, outgoing.count - offset, room)
            let end = offset + count == outgoing.count
            let start = outgoing.startIndex + offset
            emit(sendNext, end ? [.ack, .psh] : .ack, outgoing[start..<start + count])
            sendNext &+= UInt32(count)
            offset += count
        }
        if offset == outgoing.count && hostFinished && !finSent {
            emit(sendNext, [.fin, .ack])
            finSent = true
            sendNext &+= 1
        }
        if Self.ahead(sendNext, of: sendHighest) > 0 { sendHighest = sendNext }
        if sendNext == sendUnacknowledged && !(guestWindow == 0 && !outgoing.isEmpty) {
            deadline = nil
        } else if deadline == nil {
            armTimer()
        }
        fill()
    }

    private func fill() {
        guard !reading, !hostFinished, state == .established, outgoing.count < Self.readLimit else { return }
        reading = true
        peer.read { [weak self] data, complete, failed in self?.filled(data, complete, failed) }
    }

    private func filled(_ data: Data?, _ complete: Bool, _ failed: Bool) {
        guard state != .closed else { return }
        reading = false
        if let data { outgoing += data }
        if failed && !guestFinished { return close(reset: true) }
        if complete || failed { hostFinished = true }
        pump()
    }

    /// Go back to the oldest unacknowledged byte and send again, a byte into a closed window.
    private func resend() {
        sendNext = sendUnacknowledged
        if finSent && !finAcknowledged { finSent = false }
        deadline = nil
        pump(probing: true)
    }

    // MARK: Time and ending

    func timedOut() {
        retransmissions += 1
        guard retransmissions <= Self.mostRetransmissions else { return close(reset: true) }
        interval = min(2 * interval, Self.longestInterval)
        if state == .opening {
            offerConnection()
            armTimer()
            return
        }
        resend()
        let waiting = sendNext != sendUnacknowledged || (guestWindow == 0 && !outgoing.isEmpty)
        if deadline == nil && state == .established && waiting { armTimer() }
    }

    private func finishIfDone() {
        if guestFinished && finAcknowledged && writesInFlight == 0 { close(reset: false) }
    }

    func close(reset: Bool) {
        guard state != .closed else { return }
        if reset {
            owner.send(key, sequence: state == .connecting ? 0 : sendNext, acknowledgement: receiveNext,
                       flags: [.rst, .ack], window: 0)
        }
        state = .closed
        deadline = nil
        peer.close()
        if owner.flows[key] === self { owner.flows[key] = nil }
    }

    /// The network is stopping: let the peer go without a word to the guest.
    func abandon() {
        state = .closed
        deadline = nil
        peer.close()
    }
}
