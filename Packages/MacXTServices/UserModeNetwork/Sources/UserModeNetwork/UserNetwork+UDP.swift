// UDP from the guest: the gateway's own services, and forwarding to the Mac's network.
// From CLEANROOM_II.md, sections 4.5 and 4.10.
// Manual: none for the forwarding, which is MacXT's own; the services' are named in
//   GatewayServices.swift.
import Foundation
import Network

extension UserNetwork {
    // MARK: UDP

    func udp(_ datagram: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard datagram.count >= 8 else { return }
        let length = Int(Self.word(datagram, 4))
        guard length >= 8, length <= datagram.count else { return }
        let sourcePort = Self.word(datagram, 0), port = Self.word(datagram, 2)
        let payload = Array(datagram.dropFirst(8).prefix(length - 8))
        let sender = (source, sourcePort), local = Self.isLocal(destination)

        switch port {
        case 67:
            bootp(payload)
        case 520 where local:
            if payload.count >= 4 && payload[0] == 1 { announceRoute(to: sender) }
        case 123 where local:
            timeOfDay(payload, asked: destination, by: sender)
        case _ where NetInfoServer.ports.contains(port) && (destination == Self.gateway || destination & 0xFF == 0xFF):
            if let answer = netInfo.reply(to: payload) { emitUDP(from: (Self.gateway, port), to: sender, answer) }
        case 53 where destination == Self.nameServer:
            if let answer = Self.localName(payload) {
                emitUDP(from: (Self.nameServer, 53), to: sender, answer)
            } else {
                forward(payload, from: sourcePort, to: destination, port)
            }
        default:
            forward(payload, from: sourcePort, to: destination, port)
        }
    }

    /// Where on the host a guest address leads: the gateway is the host (or `gatewayHost`),
    /// the name server is the host's name server, the rest of the local network is nowhere.
    func host(for address: UInt32) -> NWEndpoint.Host? {
        switch address {
        case Self.gateway: return NWEndpoint.Host(gatewayHost)
        case Self.nameServer: return NWEndpoint.Host(hostNameServer)
        case _ where Self.isLocal(address): return nil
        default: return IPv4Address(Data(Self.bytes(address))).map { .ipv4($0) }
        }
    }

    func forward(_ payload: [UInt8], from guestPort: UInt16, to destination: UInt32, _ port: UInt16) {
        let key = FlowKey(guestPort: guestPort, address: destination, port: port)
        if let flow = datagrams[key] {
            flow.lastUsed = .now()
            flow.connection.send(content: Data(payload), completion: .idempotent)
            return
        }
        guard let host = host(for: destination), let remotePort = NWEndpoint.Port(rawValue: port) else { return }
        let flow = Datagrams(NWConnection(host: host, port: remotePort, using: .udp))
        datagrams[key] = flow
        flow.connection.start(queue: queue)
        listen(flow, key)
        flow.connection.send(content: Data(payload), completion: .idempotent)
    }

    func listen(_ flow: Datagrams, _ key: FlowKey) {
        flow.connection.receiveMessage { [weak self, weak flow] data, _, _, error in
            guard let self, let flow else { return }
            if let data, !data.isEmpty, self.datagrams[key] === flow {
                flow.lastUsed = .now()
                self.emitUDP(from: (key.address, key.port), to: (self.guestAddress, key.guestPort), Array(data))
            }
            if error == nil { self.listen(flow, key) }
        }
    }
}
