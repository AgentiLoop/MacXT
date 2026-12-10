// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation
import Network

final class UserTCP: @unchecked Sendable {
    private unowned let network: UserNetwork
    private var tcp: [UserNetwork.FlowKey: TCPFlow] = [:]
    private typealias FlowKey = UserNetwork.FlowKey

    init(network: UserNetwork) { self.network = network }

    func stop() {
        for flow in tcp.values { flow.peer.close() }
        tcp.removeAll()
    }

    func tick(_ now: DispatchTime) {
        for flow in tcp.values where flow.deadline.map({ now >= $0 }) == true { flow.timeout() }
    }

    private static let fin: UInt8 = 0x01, syn: UInt8 = 0x02, rst: UInt8 = 0x04, psh: UInt8 = 0x08, ack: UInt8 = 0x10

    private func emitTCP(_ key: FlowKey, sequence: UInt32, acknowledgement: UInt32, flags: UInt8, window: UInt16,
                         options: [UInt8] = [], _ payload: ArraySlice<UInt8> = []) {
        var segment: [UInt8] = [
            UInt8(key.port >> 8), UInt8(truncatingIfNeeded: key.port),
            UInt8(key.guestPort >> 8), UInt8(truncatingIfNeeded: key.guestPort),
            UInt8(sequence >> 24), UInt8(truncatingIfNeeded: sequence >> 16),
            UInt8(truncatingIfNeeded: sequence >> 8), UInt8(truncatingIfNeeded: sequence),
            UInt8(acknowledgement >> 24), UInt8(truncatingIfNeeded: acknowledgement >> 16),
            UInt8(truncatingIfNeeded: acknowledgement >> 8), UInt8(truncatingIfNeeded: acknowledgement),
            UInt8(5 + options.count / 4) << 4, flags,
            UInt8(window >> 8), UInt8(truncatingIfNeeded: window), 0, 0, 0, 0
        ]
        segment.reserveCapacity(20 + options.count + payload.count)
        segment.append(contentsOf: options)
        segment.append(contentsOf: payload)
        let sum = UserNetwork.checksum(segment, sum: UserNetwork.pseudoSum(key.address, network.guestAddress, 6, segment.count))
        segment[16] = UInt8(sum >> 8)
        segment[17] = UInt8(truncatingIfNeeded: sum)
        network.emitIP(6, from: key.address, segment)
    }

    func input(_ segment: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard segment.count >= 20 else { return }
        let base = segment.startIndex
        let key = FlowKey(guestPort: UserNetwork.word(segment, 0), address: destination, port: UserNetwork.word(segment, 2))
        let sequence = UserNetwork.long(segment, 4), acknowledgement = UserNetwork.long(segment, 8)
        let offset = Int(segment[base + 12] >> 4) * 4, flags = segment[base + 13]
        guard offset >= 20, offset <= segment.count else { return }
        let payload = segment[(base + offset)...]
        if let flow = tcp[key] {
            // A new connection from the same port: the machine has forgotten the old one.
            if flags & Self.syn != 0, flags & Self.ack == 0, flow.state == .established || flow.state == .closed {
                flow.close(reset: false)
            } else {
                return flow.input(sequence: sequence, acknowledgement: acknowledgement, flags: flags,
                                  window: UserNetwork.word(segment, 14), payload)
            }
        }
        guard flags & Self.rst == 0 else { return }
        var peer: (any StreamPeer)?
        if flags & (Self.syn | Self.ack) == Self.syn {
            if destination == UserNetwork.gateway, let make = network.services[key.port] {
                peer = ServicePeer(make())
            } else if let host = network.host(for: destination), let port = NWEndpoint.Port(rawValue: key.port) {
                let options = NWProtocolTCP.Options()
                options.noDelay = true
                options.connectionTimeout = 30
                peer = HostPeer(NWConnection(host: host, port: port, using: NWParameters(tls: nil, tcp: options)))
            }
        }
        guard let peer else {
            // Nothing is listening for this: reset.
            let length = UInt32(payload.count) + (flags & (Self.syn | Self.fin) != 0 ? 1 : 0)
            return flags & Self.ack != 0
                ? emitTCP(key, sequence: acknowledgement, acknowledgement: 0, flags: Self.rst, window: 0)
                : emitTCP(key, sequence: 0, acknowledgement: sequence &+ length, flags: Self.rst | Self.ack, window: 0)
        }
        // The machine's largest segment, from its options; 536 if it names none.
        var segmentSize = 536, index = base + 20
        while index + 1 < base + offset, segment[index] != 0 {
            if segment[index] == 1 { index += 1; continue }
            if segment[index] == 2, index + 3 < base + offset { segmentSize = Int(UserNetwork.word(segment, index - base + 2)) }
            index += max(2, Int(segment[index + 1]))
        }
        let flow = TCPFlow(network: self, key: key, peer: peer, initialSequence: sequence,
                           segmentSize: min(max(segmentSize, 64), 1460), window: Int(UserNetwork.word(segment, 14)))
        tcp[key] = flow
        flow.connect()
    }

    /// The other end of one of the machine's TCP connections. Its callbacks come on the
    /// network's queue.
    private protocol StreamPeer: AnyObject {
        /// Opens it; `ready` hears true once it is open, and false if it fails then or later.
        func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void)
        /// Sends `data`, and with `final` the end; `done` hears whether that worked.
        func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void)
        /// Waits for bytes from it: some, the end, or a failure.
        func read(_ done: @escaping @Sendable (_ data: Data?, _ complete: Bool, _ failed: Bool) -> Void)
        /// The machine has acknowledged everything read so far.
        func drained()
        func close()
    }

    /// A connection of the Mac's.
    private final class HostPeer: StreamPeer, @unchecked Sendable {
        let connection: NWConnection
        init(_ connection: NWConnection) { self.connection = connection }

        func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
            connection.stateUpdateHandler = { update in
                switch update {
                case .ready: ready(true)
                // Waiting is what a refused connection does.
                case .failed, .waiting: ready(false)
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
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                done(data, complete, error != nil)
            }
        }

        func drained() {}

        func close() {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
    }

    private final class Weak<Object: AnyObject>: @unchecked Sendable {
        weak var value: Object?
        init(_ value: Object) { self.value = value }
    }

    /// A service of this program.
    private final class ServicePeer: StreamPeer, @unchecked Sendable {
        let service: any GuestService
        private var queue: DispatchQueue?
        private var outgoing = Data()
        private var finished = false, closed = false
        private var waiting: (@Sendable (Data?, Bool, Bool) -> Void)?
        init(_ service: any GuestService) { self.service = service }

        func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
            self.queue = queue
            let peer = Weak(self)
            service.opened(send: { data in queue.async { peer.value?.deliver(data, end: false) } },
                           close: { queue.async { peer.value?.deliver(Data(), end: true) } })
            queue.async { ready(true) }
        }

        private func deliver(_ data: Data, end: Bool) {
            guard !closed, !finished else { return }
            outgoing.append(data)
            finished = end
            guard let waiting, !outgoing.isEmpty || finished else { return }
            self.waiting = nil
            let data = outgoing
            outgoing = Data()
            waiting(data, finished, false)
        }

        func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
            if let data, !data.isEmpty { service.received(data) }
            // The machine is done sending: so is the service.
            if final {
                closed = true
                service.closed()
                finished = true
                if let waiting { self.waiting = nil; waiting(nil, true, false) }
            }
            queue?.async { done(true) }
        }

        func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) {
            guard outgoing.isEmpty, !finished else {
                let data = outgoing
                outgoing = Data()
                return done(data, finished, false)
            }
            waiting = done
        }

        func drained() { if !closed { service.drained() } }

        func close() {
            waiting = nil
            guard !closed else { return }
            closed = true
            service.closed()
        }
    }

    /// The NetInfo programs over TCP: calls in, replies out.
    final class NetInfoConnection: GuestService {
        private let server: NetInfoServer
        private var buffer: [UInt8] = []
        private var send: (@Sendable (Data) -> Void)?
        init(_ server: NetInfoServer) { self.server = server }
        func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) { self.send = send }
        func received(_ data: Data) {
            buffer += data
            let replies = server.replies(in: &buffer)
            if !replies.isEmpty { send?(Data(replies)) }
        }
        func drained() {}
        func closed() { send = nil }
    }

    /// One of the machine's TCP connections and what is at its other end.
    private final class TCPFlow: @unchecked Sendable {
        enum State { case connecting, opening, established, closed }
        unowned let network: UserTCP
        let key: FlowKey
        let peer: any StreamPeer
        private(set) var state = State.connecting
        // The machine's next sequence number, and ours: first unacknowledged, next to
        // send, and the highest sent.
        private var receiveNext: UInt32
        private let initialSequence = UInt32.random(in: 0...UInt32.max)
        private var sendUnacknowledged: UInt32, sendNext: UInt32, sendHighest: UInt32
        private var window: Int
        private let segmentSize: Int
        // What the Mac's side has sent and the machine not yet acknowledged.
        private var buffer: ArraySlice<UInt8> = []
        private var hostFinished = false, finishSent = false, finishAcknowledged = false
        private var guestFinished = false
        // Bytes handed to the Mac's connection that it has not yet taken.
        private var pendingWrites = 0
        private var reading = false
        private var advertised = 0
        private var duplicates = 0
        private var retransmissions = 0
        private var interval = 0.5
        private(set) var deadline: DispatchTime?

        init(network: UserTCP, key: FlowKey, peer: any StreamPeer, initialSequence: UInt32, segmentSize: Int, window: Int) {
            self.network = network
            self.key = key
            self.peer = peer
            receiveNext = initialSequence &+ 1
            sendUnacknowledged = self.initialSequence
            sendNext = self.initialSequence
            sendHighest = self.initialSequence
            self.segmentSize = segmentSize
            self.window = window
        }

        func connect() {
            peer.open(on: network.network.queue) { [weak self] ready in
                guard let self, self.state != .closed else { return }
                guard ready else {
                    // Once either end has said all it had, the other's going away is the
                    // end of the connection and no error.
                    if self.hostFinished { return }
                    guard self.guestFinished, self.state == .established else { return self.close(reset: true) }
                    self.hostFinished = true
                    return self.pump()
                }
                if self.state == .connecting {
                    self.state = .opening
                    self.sendOpening()
                }
            }
        }

        private var offeredWindow: UInt16 { UInt16(max(0, 0xFFFF - pendingWrites)) }

        private func emit(sequence: UInt32, flags: UInt8, options: [UInt8] = [], _ payload: ArraySlice<UInt8> = []) {
            advertised = Int(offeredWindow)
            network.emitTCP(key, sequence: sequence, acknowledgement: receiveNext, flags: flags, window: offeredWindow,
                            options: options, payload)
        }

        private func sendOpening() {
            emit(sequence: initialSequence, flags: UserTCP.syn | UserTCP.ack, options: [2, 4] + UserNetwork.bytes(UInt16(1460)))
            deadline = .now() + interval
        }

        private func difference(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

        func input(sequence: UInt32, acknowledgement: UInt32, flags: UInt8, window: UInt16, _ payload: ArraySlice<UInt8>) {
            if flags & UserTCP.rst != 0 { return close(reset: false) }
            switch state {
            case .connecting, .closed: return
            case .opening:
                if flags & UserTCP.syn != 0 { return sendOpening() }
                guard flags & UserTCP.ack != 0, acknowledgement == initialSequence &+ 1 else { return }
                state = .established
                sendUnacknowledged = acknowledgement
                sendNext = acknowledgement
                sendHighest = acknowledgement
                deadline = nil
                retransmissions = 0
            case .established: break
            }
            if flags & UserTCP.ack != 0 {
                acknowledged(acknowledgement, window: Int(window), plain: payload.isEmpty && flags & UserTCP.fin == 0)
            }
            guard state == .established else { return }
            if sequence == receiveNext {
                if !payload.isEmpty, !guestFinished {
                    receiveNext &+= UInt32(payload.count)
                    write(Data(payload), final: false)
                }
                if flags & UserTCP.fin != 0, !guestFinished {
                    guestFinished = true
                    receiveNext &+= 1
                    write(nil, final: true)
                }
                if !payload.isEmpty || flags & UserTCP.fin != 0 { emit(sequence: sendNext, flags: UserTCP.ack) }
            } else if !payload.isEmpty || flags & UserTCP.fin != 0 {
                // Out of order, or again: say what is expected.
                emit(sequence: sendNext, flags: UserTCP.ack)
            }
            finishIfDone()
        }

        private func write(_ data: Data?, final: Bool) {
            let count = data?.count ?? 0
            pendingWrites += max(count, 1)
            peer.write(data, final: final) { [weak self] sent in
                guard let self, self.state != .closed else { return }
                self.pendingWrites -= max(count, 1)
                guard sent || self.hostFinished else { return self.close(reset: true) }
                // The window had closed and is open again: tell the machine.
                if self.advertised < self.segmentSize, Int(self.offeredWindow) >= self.segmentSize {
                    self.emit(sequence: self.sendNext, flags: UserTCP.ack)
                }
                self.finishIfDone()
            }
        }

        private func acknowledged(_ acknowledgement: UInt32, window: Int, plain: Bool) {
            let count = difference(acknowledgement, sendUnacknowledged)
            if count > 0, difference(acknowledgement, sendHighest) <= 0 {
                var bytes = count
                if hostFinished, bytes == buffer.count + 1 {
                    finishSent = true
                    finishAcknowledged = true
                    bytes -= 1
                }
                buffer.removeFirst(min(bytes, buffer.count))
                if buffer.isEmpty {
                    buffer = []
                } else if buffer.startIndex >= 128 * 1024 && buffer.startIndex >= buffer.count {
                    buffer = Array(buffer)[...]
                }
                sendUnacknowledged = acknowledgement
                if difference(sendNext, sendUnacknowledged) < 0 { sendNext = sendUnacknowledged }
                duplicates = 0
                retransmissions = 0
                interval = 0.5
                deadline = nil
                if buffer.isEmpty, !hostFinished { peer.drained() }
            } else if count == 0, plain, sendNext != sendUnacknowledged, window == self.window {
                duplicates += 1
                if duplicates == 3 { resend() }
            }
            self.window = window
            pump()
        }

        /// Sends what the window allows of what is waiting, then the end if that is all.
        private func pump(probing: Bool = false) {
            guard state == .established else { return }
            var offset = difference(sendNext, sendUnacknowledged)
            while offset < buffer.count {
                let room = max(window, probing ? 1 : 0) - offset
                guard room > 0 else { break }
                let count = min(segmentSize, buffer.count - offset, room)
                emit(sequence: sendNext, flags: UserTCP.ack | (offset + count == buffer.count ? UserTCP.psh : 0),
                     buffer[buffer.startIndex + offset..<buffer.startIndex + offset + count])
                sendNext &+= UInt32(count)
                offset += count
            }
            if offset == buffer.count, hostFinished, !finishSent {
                emit(sequence: sendNext, flags: UserTCP.fin | UserTCP.ack)
                finishSent = true
                sendNext &+= 1
            }
            if difference(sendNext, sendHighest) > 0 { sendHighest = sendNext }
            if sendNext == sendUnacknowledged && !(window == 0 && !buffer.isEmpty) {
                deadline = nil
            } else if deadline == nil {
                deadline = .now() + interval
            }
            read()
        }

        private func read() {
            guard !reading, !hostFinished, state == .established, buffer.count < 128 * 1024 else { return }
            reading = true
            peer.read { [weak self] data, complete, failed in
                guard let self, self.state != .closed else { return }
                self.reading = false
                if let data, !data.isEmpty { self.buffer.append(contentsOf: data) }
                // An error after the machine has said all it had is the end like any other.
                if failed, !self.guestFinished { return self.close(reset: true) }
                if complete || failed { self.hostFinished = true }
                self.pump()
            }
        }

        // Everything from the first unacknowledged byte goes again.
        private func resend() {
            sendNext = sendUnacknowledged
            if finishSent, !finishAcknowledged { finishSent = false }
            deadline = nil
            pump(probing: true)
        }

        /// The machine has not acknowledged in time.
        func timeout() {
            retransmissions += 1
            // Five minutes of silence: the machine is gone.
            if retransmissions > 40 { return close(reset: true) }
            interval = min(interval * 2, 8)
            if state == .opening { return sendOpening() }
            resend()
            if deadline == nil, state == .established, sendNext != sendUnacknowledged || (window == 0 && !buffer.isEmpty) {
                deadline = .now() + interval
            }
        }

        private func finishIfDone() {
            if guestFinished, finishAcknowledged, pendingWrites == 0 { close(reset: false) }
        }

        /// Ends the connection on both sides, with a reset to the machine if `reset`.
        func close(reset: Bool) {
            guard state != .closed else { return }
            if reset {
                network.emitTCP(key, sequence: state == .connecting ? 0 : sendNext, acknowledgement: receiveNext,
                                flags: UserTCP.rst | UserTCP.ack, window: 0)
            }
            state = .closed
            deadline = nil
            peer.close()
            if network.tcp[key] === self { network.tcp[key] = nil }
        }
    }
}
