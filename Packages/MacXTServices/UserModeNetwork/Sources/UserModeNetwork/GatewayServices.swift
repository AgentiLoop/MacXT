// What the gateway answers over UDP: BOOTP and DHCP, RIP, NTP and the two local DNS names.
// From CLEANROOM_II.md, sections 4.6–4.9.
// Manual: RFC 951 (BOOTP), RFC 2131/2132 (DHCP), RFC 1058 (RIP version 1), RFC 1305 (NTP),
//   RFC 1035 (DNS). NeXT's vendor form of BOOTP and the names served are [compat].
import Foundation

extension Gateway {
    // MARK: Gateway services over UDP

    /// BOOTP for NeXTSTEP (the "NeXT" vendor area) and the DHCP that later systems speak.
    func bootp(_ request: Fields) {
        guard request.count >= 236, request[0..<3].elementsEqual([1, 1, 6]) else { return }
        var vendor: [UInt8] = []
        if request.count >= 240 {
            let cookie = request[236..<240]
            if cookie.elementsEqual("NeXT".utf8) {
                vendor = cookie + [1]
            } else if cookie.elementsEqual([99, 130, 83, 99]) {
                guard let type = Self.dhcpMessageType(Fields(request.from(240))) else { return }
                vendor = cookie + Self.dhcpOptions(answering: type)
            }
        }
        // The fixed part by its fields; what is not named is 0.
        var reply = [UInt8](repeating: 0, count: 236)
        func put<Bytes: Collection>(_ bytes: Bytes, at offset: Int) where Bytes.Element == UInt8 {
            reply.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        put([2, 1, 6], at: 0)
        put(request[4..<8], at: 4)                              // the transaction
        put(UserNetwork.bytes(UserNetwork.guest), at: 16)       // your address
        put(UserNetwork.bytes(UserNetwork.gateway), at: 20)     // the server's
        put(UserNetwork.bytes(UserNetwork.gateway), at: 24)     // the relay's
        put(request[28..<44], at: 28)                           // the hardware address
        put(UserNetwork.gatewayName.utf8, at: 44)               // the server's name
        put(request[108..<236], at: 108)                        // the boot file
        reply += vendor
        reply += repeatElement(0, count: max(0, 300 - reply.count))
        emitUDP(from: (UserNetwork.gateway, 67), to: (UserNetwork.guest, 68), reply)
        announceRouteSoon()
    }

    /// In the order of RFC 2132's option numbers, behind the message type; a client may not
    /// depend on any order.
    private static func dhcpOptions(answering type: UInt8) -> [UInt8] {
        let answers: [UInt8: UInt8] = [1: 2, 3: 5]              // DISCOVER: OFFER; REQUEST: ACK
        let options: [(UInt8, [UInt8])] = [
            (1, UserNetwork.bytes(UserNetwork.mask)), (3, UserNetwork.bytes(UserNetwork.gateway)),
            (6, UserNetwork.bytes(UserNetwork.nameServer)), (12, Array(UserNetwork.guestName.utf8)),
            (51, UserNetwork.bytes(UInt32(86_400))), (54, UserNetwork.bytes(UserNetwork.gateway)),
        ]
        return ((answers[type].map { [(53, [$0])] } ?? []) + options)
            .flatMap { [$0.0, UInt8($0.1.count)] + $0.1 } + [255]
    }

    /// The DHCP message type option, 0 when there is none, nil for malformed options.
    private static func dhcpMessageType(_ options: Fields) -> UInt8? {
        var at = 0, type: UInt8 = 0
        while at < options.count, options.byte(at) != 255 {
            guard options.byte(at) != 0 else { at += 1; continue }
            guard at + 1 < options.count, case let length = Int(options.byte(at + 1)), at + 2 + length <= options.count else { return nil }
            if options.byte(at) == 53 {
                guard length == 1 else { return nil }
                type = options.byte(at + 2)
            }
            at += 2 + length
        }
        return type
    }

    /// RIP: "I am the default route."
    func announceRoute(to destination: Endpoint = (0xFFFF_FFFF, 520)) {
        let entry: [UInt8] = [0, 2, 0, 0] + Array(repeating: 0, count: 12) + [0, 0, 0, 1]
        emitUDP(from: (UserNetwork.gateway, 520), to: destination, [2, 1, 0, 0] + entry)
    }

    /// NTP, as a stratum 1 server whose clock is the host's.
    func timeOfDay(_ request: Fields, asked destination: UInt32, by sender: Endpoint) {
        guard request.count >= 48 else { return }
        let now = UserNetwork.bytes(Self.ntpTime(Date().timeIntervalSince1970))
        var reply: [UInt8] = [request.byte(0) & 0x38 | 4, 1, request.byte(2), 0xEC, 0, 0, 0, 0, 0, 0, 0, 0]
        reply += "LOCL".utf8
        reply += now + request[40..<48] + now + now             // set, asked, received, sent
        let from = destination & 0xFF != 0xFF ? destination : UserNetwork.gateway
        emitUDP(from: (from, 123), to: sender, reply)
    }

    /// Seconds since 1900 and their fraction, 32 bits each. The seconds begin again at 0 in
    /// February 2036, as RFC 1305 has it.
    static func ntpTime(_ unixTime: Double) -> UInt64 {
        let seconds = unixTime.rounded(.down)
        return UInt64(Int64(seconds) + 2_208_988_800) << 32 | UInt64((unixTime - seconds) * 4_294_967_296)
    }

    /// A DNS answer for the two names on this network, forward and reverse; nil for anything else.
    static func localName(_ query: Fields) -> [UInt8]? {
        guard query.count > 16, query.byte(2) & 0xF8 == 0, query.word(4) == 1 else { return nil }
        var labels: [String] = [], at = 12
        while at < query.count, query.byte(at) != 0 {
            let end = at + 1 + Int(query.byte(at))
            guard query.byte(at) < 64, end < query.count else { return nil }
            labels.append(String(decoding: query[at + 1..<end], as: UTF8.self).lowercased())
            at = end
        }
        guard at + 4 < query.count, query.word(at + 3) == 1 else { return nil }
        let type = query.word(at + 1), hosts = [(UserNetwork.guestName, UserNetwork.guest), (UserNetwork.gatewayName, UserNetwork.gateway)]

        let data: [UInt8]
        switch type {
        case 1:
            guard labels.count == 1, let host = hosts.first(where: { $0.0 == labels[0] }) else { return nil }
            data = UserNetwork.bytes(host.1)
        case 12:
            guard labels.count == 6, labels[1...].elementsEqual(["4", "7", "10", "in-addr", "arpa"]),
                  let last = Int(labels[0]), (0...255).contains(last),
                  let host = hosts.first(where: { $0.1 == UserNetwork.network | UInt32(last) }) else { return nil }
            data = [UInt8(host.0.utf8.count)] + host.0.utf8 + [0]
        default:
            return nil
        }
        var reply = query[0..<2] + [0x85, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]
        reply += query[12..<at + 5]                             // the question
        reply += [0xC0, 0x0C] + UserNetwork.bytes(type) + [0, 1] + UserNetwork.bytes(UInt32(3600))
        reply += UserNetwork.bytes(UInt16(data.count)) + data
        return Array(reply)
    }
}
