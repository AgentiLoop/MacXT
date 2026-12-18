// The gateway's ICMP answers. From CLEANROOM_II.md, section 4.4.
// Manual: RFC 792 (ICMP echo), RFC 950 (address-mask request).
import Foundation

extension UserNetwork {
    // MARK: ICMP

    func icmp(_ message: [UInt8], from source: UInt32, to destination: UInt32) {
        guard message.count >= 8 else { return }
        switch message[0] {
        case 8 where Self.isLocal(destination):
            var reply = [0, 0, 0, 0] + message.dropFirst(4)
            Self.put(Self.checksum(reply), into: &reply, at: 2)
            let broadcast = destination == 0xFFFF_FFFF || destination == Self.broadcast
            emitIP(1, from: broadcast ? Self.gateway : destination, to: source, reply)
        case 8:
            ping(message, destination)
        case 17 where message.count >= 12 && Self.isLocal(destination):
            var reply = [18, 0, 0, 0] + message[4..<8] + Self.bytes(Self.mask)
            Self.put(Self.checksum(reply), into: &reply, at: 2)
            emitIP(1, from: Self.gateway, to: source == 0 ? 0xFFFF_FFFF : source, reply)
        default:
            break
        }
    }

    /// Echo requests leave through an unprivileged ICMP socket; replies come back to the guest.
    func ping(_ message: [UInt8], _ destination: UInt32) {
        if pings == nil {
            let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard socket >= 0 else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
            source.setEventHandler { [weak self] in self?.pingReplies(socket) }
            source.setCancelHandler { close(socket) }
            source.resume()
            pings = source
        }
        guard let socket = pings.map({ Int32($0.handle) }) else { return }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = destination.bigEndian
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(socket, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    func pingReplies(_ socket: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = recv(socket, &buffer, buffer.count, 0)
        guard count >= 28, buffer[0] >> 4 == 4 else { return }
        let headerLength = Int(buffer[0] & 0xF) * 4
        guard count >= headerLength + 8, buffer[headerLength] == 0 else { return }
        emitIP(1, from: Self.long(buffer[...], 12), Array(buffer[headerLength..<count]))
    }
}
