// UDP from the guest: which of the gateway's services a datagram is for, and forwarding the rest
// to the Mac's network. From CLEANROOM_II.md, sections 4.5 and 4.10.
// Manual: RFC 768 (UDP). The forwarding is MacXT's own; the services' manuals are named in
//   GatewayServices.swift.
import Foundation
import Network

/// A UDP conversation the guest started with something outside.
final class Datagrams: @unchecked Sendable {
    /// Forgotten after so long without a datagram either way.
    static let lifetime = DispatchTimeInterval.seconds(120)

    let connection: NWConnection
    private(set) var expiry = DispatchTime.now() + lifetime

    init(_ connection: NWConnection) { self.connection = connection }

    func used() { expiry = .now() + Self.lifetime }
    func send(_ payload: ArraySlice<UInt8>) { connection.send(content: Data(payload), completion: .idempotent) }
}

extension Gateway {
    func udp(_ datagram: Fields, from source: UInt32, to destination: UInt32) {
        guard datagram.count >= 8 else { return }
        let length = Int(datagram.word(4))
        guard length >= 8, length <= datagram.count else { return }
        let port = datagram.word(2), payload = Fields(datagram[8..<length])
        let sender: Endpoint = (source, datagram.word(0)), local = UserNetwork.isLocal(destination)

        if destination == UserNetwork.gateway || destination & 0xFF == 0xFF && local,
           programs.take(payload.bytes, to: port, from: sender.port, home: queue, reply: { [weak self] in
               guard let self, !stopped else { return }
               emitUDP(from: (UserNetwork.gateway, port), to: sender, $0)
           }) { return }

        switch port {
        case 67 where destination == UserNetwork.gateway || destination == 0xFFFF_FFFF || destination == UserNetwork.network | ~UserNetwork.mask || destination == UserNetwork.network:
            bootp(payload)
        case 520 where local:
            if payload.count >= 4 && payload.byte(0) == 1 { announceRoute(to: sender) }
        case 123 where local:
            timeOfDay(payload, asked: destination, by: sender)
        case _ where NetInfoServer.ports.contains(port) && (destination == UserNetwork.gateway || destination & 0xFF == 0xFF):
            if let answer = netInfo.reply(to: Array(payload.bytes)) { emitUDP(from: (UserNetwork.gateway, port), to: sender, answer) }
        case 53 where destination == UserNetwork.nameServer:
            guard let answer = Self.localName(payload) else { fallthrough }
            emitUDP(from: (UserNetwork.nameServer, 53), to: sender, answer)
        default:
            forward(payload.bytes, FlowKey(guestPort: sender.port, address: destination, port: port))
        }
    }

    /// Where on the host a guest address leads: the gateway is the host (or `gatewayHost`),
    /// the name server is the host's name server, the rest of the local network is nowhere.
    func host(for address: UInt32) -> NWEndpoint.Host? {
        switch address {
        case UserNetwork.gateway: return NWEndpoint.Host(gatewayHost)
        case UserNetwork.nameServer: return Optional(hostNameServer).map { NWEndpoint.Host($0) }
        case _ where UserNetwork.isLocal(address): return nil
        default: return IPv4Address(Data(UserNetwork.bytes(address))).map { .ipv4($0) }
        }
    }

    private func forward(_ payload: ArraySlice<UInt8>, _ key: FlowKey) {
        guard let host = host(for: key.address), let port = NWEndpoint.Port(rawValue: key.port) else { return }
        let endpoint = NWEndpoint.hostPort(host: host, port: port)
        if let flow = datagrams[key], flow.connection.endpoint == endpoint {
            flow.used()
            return flow.send(payload)
        }
        datagrams[key]?.connection.cancel()
        let flow = Datagrams(NWConnection(host: host, port: port, using: .udp))
        datagrams[key] = flow
        wake(at: flow.expiry)
        flow.connection.start(queue: queue)
        listen(flow, key)
        flow.send(payload)
    }

    private func listen(_ flow: Datagrams, _ key: FlowKey) {
        flow.connection.receiveMessage { [weak self, weak flow] data, _, _, error in
            guard let self, let flow, datagrams[key] === flow else { return }
            if let data, !data.isEmpty {
                flow.used()
                emitUDP(from: (key.address, key.port), to: (guestAddress, key.guestPort), data)
            }
            if error == nil { listen(flow, key) }
        }
    }

    // MARK: Time

    var nextDatagramExpiry: DispatchTime? { datagrams.values.map(\.expiry).min() }

    func dropStaleDatagrams(_ now: DispatchTime) {
        for (key, flow) in datagrams where flow.expiry <= now {
            flow.connection.cancel()
            datagrams[key] = nil
        }
    }
}
