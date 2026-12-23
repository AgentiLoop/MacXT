// The gateway's ICMP answers, and pings that go out through the Mac. From CLEANROOM_II.md,
// section 4.4.
// Manual: RFC 792 (ICMP echo), RFC 950 (address-mask request).
import Foundation

extension Gateway {
    func icmp(_ message: Fields, from source: UInt32, to destination: UInt32) {
        guard message.count >= 8 else { return }
        switch message.byte(0) {
        case 8 where UserNetwork.isLocal(destination):
            let broadcast = destination == 0xFFFF_FFFF || destination == UserNetwork.broadcast
            answer(0, message.from(4), from: broadcast ? UserNetwork.gateway : destination, to: source)
        case 8:
            if echo == nil { echo = EchoSocket(queue: queue) { [weak self] in self?.emitIP(1, from: $0, $1) } }
            echo?.send(message.bytes, to: destination)
        case 17 where message.count >= 12 && UserNetwork.isLocal(destination):
            answer(18, message[4..<8] + UserNetwork.bytes(UserNetwork.mask),
                   from: UserNetwork.gateway, to: source == 0 ? 0xFFFF_FFFF : source)
        default:
            break
        }
    }

    /// A message of `type`, code 0, with `rest` after its checksum.
    private func answer(_ type: UInt8, _ rest: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        var message = [type, 0, 0, 0] + rest
        message.replaceSubrange(2..<4, with: UserNetwork.bytes(UserNetwork.checksum(message)))
        emitIP(1, from: source, to: destination, message)
    }
}

/// Echo requests leave through an unprivileged ICMP socket; replies come back to the guest.
final class EchoSocket {
    private let socket: Int32
    private let source: DispatchSourceRead

    /// `reply` gets the address that answered and its message.
    init?(queue: DispatchQueue, reply: @escaping (UInt32, [UInt8]) -> Void) {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard socket >= 0 else { return nil }
        self.socket = socket
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = recv(socket, &buffer, buffer.count, 0)
            guard count >= 28, buffer[0] >> 4 == 4 else { return }
            let packet = Fields(buffer[..<count]), headerLength = Int(buffer[0] & 0xF) * 4
            guard count >= headerLength + 8, packet.byte(headerLength) == 0 else { return }
            reply(packet.long(12), Array(packet.from(headerLength)))
        }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
    }

    func close() { source.cancel() }

    func send(_ message: ArraySlice<UInt8>, to destination: UInt32) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = destination.bigEndian
        _ = message.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
