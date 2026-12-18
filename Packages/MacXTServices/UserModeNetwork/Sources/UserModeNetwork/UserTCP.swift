// The gateway's TCP: the table of connections and the segments that arrive without one.
// From CLEANROOM_II.md, section 4.13.
// Manual: none named; the TCP the gateway speaks to the guest is specified in 4.13.
import Foundation
import Network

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
    var flows: [Key: Flow] = [:]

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
    func send(_ key: Key, sequence: UInt32, acknowledgement: UInt32, flags: Flags, window: Int,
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
