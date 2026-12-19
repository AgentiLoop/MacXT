// What the gateway answers over UDP: BOOTP and DHCP, RIP, NTP and the two local DNS names.
// From CLEANROOM_II.md, sections 4.6–4.9.
// Manual: RFC 951 (BOOTP), RFC 2131/2132 (DHCP), RFC 1058 (RIP version 1), RFC 1305 (NTP),
//   RFC 1035 (DNS). NeXT's vendor form of BOOTP and the names served are [compat].
import Foundation

extension UserNetwork {
    // MARK: Gateway services over UDP

    /// BOOTP for NeXTSTEP (the "NeXT" vendor area) and the DHCP that later systems speak.
    func bootp(_ request: [UInt8]) {
        guard request.count >= 236, request.starts(with: [1, 1, 6]) else { return }
        let cookie = request.count >= 240 ? Array(request[236..<240]) : []
        var vendor: [UInt8] = []
        switch cookie {
        case Array("NeXT".utf8):
            vendor = cookie + [1]
        case [99, 130, 83, 99]:
            guard let type = Self.dhcpMessageType(request) else { return }
            vendor = cookie
            switch type {
            case 1: vendor += [53, 1, 2]          // DISCOVER → OFFER
            case 3: vendor += [53, 1, 5]          // REQUEST → ACK
            default: break
            }
            // In the order of RFC 2132's option numbers; a client may not depend on any order.
            let options: [(UInt8, [UInt8])] = [
                (1, Self.bytes(Self.mask)), (3, Self.bytes(Self.gateway)), (6, Self.bytes(Self.nameServer)),
                (12, Array(Self.guestName.utf8)), (51, Self.bytes(UInt32(86_400))), (54, Self.bytes(Self.gateway)),
            ]
            for (tag, value) in options { vendor += [tag, UInt8(value.count)] + value }
            vendor.append(255)
        default:
            break
        }
        var reply: [UInt8] = [2, 1, 6, 0] + request[4..<8] + Array(repeating: 0, count: 8)
        reply += Self.bytes(Self.guest) + Self.bytes(Self.gateway) + Self.bytes(Self.gateway)
        reply += request[28..<44]
        reply += Array(Self.gatewayName.utf8) + Array(repeating: 0, count: 64 - Self.gatewayName.utf8.count)
        reply += request[108..<236] + vendor
        if reply.count < 300 { reply += repeatElement(0, count: 300 - reply.count) }
        emitUDP(from: (Self.gateway, 67), to: (Self.guest, 68), reply)
        routeDue = .now()
    }

    /// The DHCP message type option, 0 when there is none, nil for malformed options.
    static func dhcpMessageType(_ request: [UInt8]) -> UInt8? {
        var at = 240, type: UInt8 = 0
        while at < request.count {
            let tag = request[at]
            if tag == 0 { at += 1; continue }
            if tag == 255 { break }
            guard at + 1 < request.count else { return nil }
            let length = Int(request[at + 1])
            guard at + 2 + length <= request.count else { return nil }
            if tag == 53 {
                guard length == 1 else { return nil }
                type = request[at + 2]
            }
            at += 2 + length
        }
        return type
    }

    /// RIP: "I am the default route."
    func announceRoute(to destination: (UInt32, UInt16) = (0xFFFF_FFFF, 520)) {
        let entry: [UInt8] = [0, 2, 0, 0] + Array(repeating: 0, count: 12) + [0, 0, 0, 1]
        emitUDP(from: (Self.gateway, 520), to: destination, [2, 1, 0, 0] + entry)
    }

    /// NTP, as a stratum 1 server whose clock is the host's.
    func timeOfDay(_ request: [UInt8], asked destination: UInt32, by sender: (UInt32, UInt16)) {
        guard request.count >= 48 else { return }
        let now = Date().timeIntervalSince1970 + 2_208_988_800
        let seconds = now.rounded(.down)
        let stamp = Self.bytes(UInt32(seconds)) + Self.bytes(UInt32((now - seconds) * 4_294_967_296))
        var reply: [UInt8] = [request[0] & 0x38 | 4, 1, request[2], 0xEC] + Array(repeating: 0, count: 8)
        reply += Array("LOCL".utf8) + stamp + request[40..<48] + stamp + stamp
        let from = Self.isLocal(destination) && destination & 0xFF != 0xFF ? destination : Self.gateway
        emitUDP(from: (from, 123), to: sender, reply)
    }

    /// A DNS answer for the two names on this network, forward and reverse; nil for anything else.
    static func localName(_ query: [UInt8]) -> [UInt8]? {
        guard query.count > 16, query[2] & 0xF8 == 0, word(query[...], 4) == 1 else { return nil }
        var labels: [String] = [], at = 12
        while at < query.count, query[at] != 0 {
            let length = Int(query[at])
            guard length < 64, at + 1 + length < query.count else { return nil }
            labels.append(String(decoding: query[at + 1..<at + 1 + length], as: UTF8.self).lowercased())
            at += 1 + length
        }
        guard at + 4 < query.count, word(query[...], at + 3) == 1 else { return nil }
        let type = word(query[...], at + 1)
        let names: [UInt32: String] = [guest: guestName, gateway: gatewayName]

        var data: [UInt8]
        switch type {
        case 1:
            guard labels.count == 1, let address = names.first(where: { $0.value == labels[0] })?.key else { return nil }
            data = bytes(address)
        case 12:
            guard labels.count == 6, Array(labels[1...]) == ["4", "7", "10", "in-addr", "arpa"],
                  let last = Int(labels[0]), (0...255).contains(last),
                  let name = names[network | UInt32(last)] else { return nil }
            data = [UInt8(name.utf8.count)] + Array(name.utf8) + [0]
        default:
            return nil
        }
        var reply = Array(query[0..<2]) + [0x85, 0x80, 0, 1, 0, 1, 0, 0, 0, 0] + query[12..<at + 5]
        reply += [0xC0, 0x0C] + bytes(type) + [0, 1] + bytes(UInt32(3600)) + bytes(UInt16(data.count)) + data
        return reply
    }
}
