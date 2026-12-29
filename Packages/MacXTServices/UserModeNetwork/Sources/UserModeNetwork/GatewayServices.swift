// Origin credit: Previous NeXT Emulator (r1901, https://sourceforge.net/projects/previous/).
// MacXT's first DHCP reply (4f9cee8, UserNetwork.swift:393-397) listed its options in the order of
// src/slirp/bootp.c:233-268; MacXT commit b5331ce records that order as Previous's. That file is
// headed "QEMU BOOTP/DHCP server", "Copyright (c) 2004 Fabrice Bellard" (lines 2-4).
// This records where the code began; it has been rewritten since. Evidence and limits: MacXT's
// Documentation/PREVIOUS_SOURCE_ATTRIBUTION_2026-12-29.md. Notices and references below still apply.
//
// What the gateway answers over UDP: BOOTP, RIP, NTP and the two local DNS names.
// From CLEANROOM_II.md, sections 4.6–4.9.
// Manual: RFC 951 (BOOTP) and RFC 1048 (its vendor area), RFC 1058 (RIP version 1), RFC 1305
//   (NTP), RFC 1035 (DNS). The BOOTP answer is MacXT2's (its VirtualNetwork), whose source for
//   NeXT's vendor area is the NEXTSTEP 3.3 kernel's _in_bootp_buildpacket and
//   _in_bootp_sendrequest. The names served are [compat].
import Foundation

extension Gateway {
    // MARK: Gateway services over UDP

    /// BOOTP: the request comes back as the reply (RFC 951), with the guest's address and the
    /// gateway as the server to go on with. The vendor area begins as the request's does. With
    /// RFC 1048's magic number the mask, the gateway, the name server and the guest's name follow,
    /// in the order of their numbers. With NeXT's the rest is zeros: the kernel takes the
    /// seventh byte for the code of a question to put to the user, and zero ends the exchange.
    func bootp(_ request: Fields) {
        guard request.count >= 236, request[0..<3].elementsEqual([1, 1, 6]) else { return }
        var reply = Array(request[0..<236])
        reply[0] = 2
        reply.replaceSubrange(16..<20, with: UserNetwork.bytes(UserNetwork.guest))      // your address
        reply.replaceSubrange(20..<24, with: UserNetwork.bytes(UserNetwork.gateway))    // the server's
        if request.count >= 240 {
            let magic = request[236..<240]
            reply += magic
            if magic.elementsEqual([99, 130, 83, 99]) {
                let fields: [(UInt8, [UInt8])] = [
                    (1, UserNetwork.bytes(UserNetwork.mask)), (3, UserNetwork.bytes(UserNetwork.gateway)),
                    (6, UserNetwork.bytes(UserNetwork.nameServer)), (12, Array(UserNetwork.guestName.utf8)),
                ]
                reply += fields.flatMap { [$0.0, UInt8($0.1.count)] + $0.1 } + [255]
            }
        }
        reply += repeatElement(0, count: max(0, 300 - reply.count))
        // The guest does not know its address yet, so the answer goes to everyone.
        emitUDP(from: (UserNetwork.gateway, 67), to: (0xFFFF_FFFF, 68), reply)
        announceRouteSoon()
    }

    /// RIP: "I am the default route."
    func announceRoute(to destination: Endpoint = (0xFFFF_FFFF, 520)) {
        let entry: [UInt8] = [0, 2, 0, 0] + Array(repeating: 0, count: 12) + [0, 0, 0, 1]
        emitUDP(from: (UserNetwork.gateway, 520), to: destination, [2, 1, 0, 0] + entry)
    }

    /// NTP, as a stratum 1 server whose clock is the host's.
    func timeOfDay(_ request: Fields, asked destination: UInt32, by sender: Endpoint) {
        guard request.count >= 48 else { return }
        let mode: UInt8
        switch request.byte(0) & 7 {
        case 1: mode = 2
        case 3: mode = 4
        default: return
        }
        let now = UserNetwork.bytes(Self.ntpTime(Date().timeIntervalSince1970))
        var reply: [UInt8] = [request.byte(0) & 0x38 | mode, 1, request.byte(2), 0xEC, 0, 0, 0, 0, 0, 0, 0, 0]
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
