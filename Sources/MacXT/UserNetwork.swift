import Foundation
import Network

/// One connection from the machine to a service of this program: a TCP connection to a
/// port of the gateway address that `UserNetwork.addService` has given to it.
protocol GuestService: AnyObject {
    /// The connection is open. `send` queues bytes for the machine and `close` ends the
    /// connection once they are delivered; both may be called from any thread.
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    /// Bytes from the machine, in order.
    func received(_ data: Data)
    /// The machine has taken everything sent so far.
    func drained()
    /// The machine has closed the connection, or it is gone.
    func closed()
}

/// A private network between the machine and the Mac, with the Mac as its gateway to
/// everything the Mac itself can reach. It needs no privileges: the machine's TCP
/// connections and UDP datagrams are carried by ordinary sockets of this process, so to
/// the outside they are the Mac's own (address translation in user space).
///
/// The network is 10.0.2.0/24. The machine is given 10.0.2.15 by BOOTP (in NeXT's or
/// DHCP's form). 10.0.2.2 is the gateway and stands for the Mac itself: a connection to
/// it reaches the Mac's loopback address. 10.0.2.3 is a name server that passes queries
/// on to the Mac's. The gateway answers ARP for every address, ICMP echo and address
/// mask requests, NTP with the Mac's time, and announces itself as the default router
/// by RIP every 30 seconds, which is how NeXTSTEP's `routed` learns its route. It is
/// also the network's NetInfo server (`NetInfoServer`), from which NeXTSTEP learns its
/// host name and the name server.
///
/// The addresses and the boot exchange are what NeXTSTEP's own client asks for:
/// for NeXT's BOOTP vendor area; what the gateway answers follows the protocols' own
/// documents: BOOTP and its vendor extensions (RFC 951, RFC 1497), the ICMP address-mask
/// reply (RFC 950), RIP (RFC 1058) and NTP (RFC 1305).
///
/// Not carried: IP fragments from the machine, protocols other than ICMP echo, UDP and
/// TCP, and connections from outside to the machine.
final class UserNetwork: NetworkAttachment, @unchecked Sendable {
    static let network: UInt32 = 0x0A00_0200, mask: UInt32 = 0xFFFF_FF00
    static let gateway = network | 2, nameServer = network | 3, guest = network | 15
    static let broadcast = network | 0xFF
    static let gatewayMAC: [UInt8] = [0x52, 0x54, 0x00, 0x12, 0x35, 0x02]
    /// The names the name server knows by itself: the machine's and the gateway's.
    static let guestName = "next", gatewayName = "mac"
    // The most a frame carries after its Ethernet and IP headers.
    private static let mtuPayload = 1480
    private static let inboundLimit = 512

    private let queue = DispatchQueue(label: "MacXT network")
    private let lock = NSLock()
    // Frames for the machine, oldest first.
    private var inbound: ArraySlice<[UInt8]> = []

    // Everything below is used on `queue` only.
    private var guestMAC = [UInt8](repeating: 0xFF, count: 6)
    private var guestAddress = UserNetwork.guest
    private var identification: UInt16 = 1
    private var tcp: [FlowKey: TCPFlow] = [:]
    private var udp: [FlowKey: UDPFlow] = [:]
    // What listens on the gateway's TCP ports in this program; the rest are the Mac's.
    private var services: [UInt16: @Sendable () -> any GuestService] = [:]
    private let netInfo = NetInfoServer(machine: UserNetwork.guestName, address: UserNetwork.guest,
                                        gatewayName: UserNetwork.gatewayName, gateway: UserNetwork.gateway,
                                        nameServer: UserNetwork.nameServer)
    private var timer: DispatchSourceTimer?
    private var routeAnnouncementDue = DispatchTime.now()
    private var echoSocket: Int32 = -1
    private var echoSource: DispatchSourceRead?
    private var stopped = false
    /// The Mac's name server, which 10.0.2.3 passes queries to.
    private let hostNameServer: String
    /// Where a connection to the gateway goes.
    private let gatewayHost: String

    /// Frames sent by and delivered to the machine, for the status line and tests.
    var counts: (sent: Int, received: Int) { lock.withLock { (sentCount, receivedCount) } }
    private var sentCount = 0, receivedCount = 0

    /// `nameServer` is the Mac's name server (its first, from /etc/resolv.conf, if nil)
    /// and `gatewayHost` what the gateway address stands for.
    init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1") {
        hostNameServer = nameServer ?? Self.systemNameServer() ?? "1.1.1.1"
        self.gatewayHost = gatewayHost
        let netInfo = netInfo
        for port in NetInfoServer.ports { services[port] = { NetInfoConnection(netInfo) } }
    }

    /// Gives TCP port `port` of the gateway address to this program: each connection the
    /// machine makes to it gets a service from `make`. Its calls come on one queue.
    func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService) {
        queue.sync { services[port] = make }
    }

    deinit { stop() }

    static func systemNameServer() -> String? {
        guard let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if words.count >= 2, words[0] == "nameserver" { return String(words[1]) }
        }
        return nil
    }

    // MARK: The machine's side

    func transmit(_ frame: [UInt8]) {
        lock.withLock { sentCount += 1 }
        queue.async { self.input(frame) }
    }

    func receive() -> [UInt8]? {
        lock.withLock {
            guard !inbound.isEmpty else { return nil }
            receivedCount += 1
            let frame = inbound.removeFirst()
            if inbound.isEmpty {
                inbound = []
            } else if inbound.startIndex >= Self.inboundLimit {
                inbound = Array(inbound)[...]
            }
            return frame
        }
    }

    /// Returns once everything transmitted so far has been dealt with (not what the
    /// Mac's sockets are still to answer).
    func settle() { queue.sync {} }

    /// Closes every connection. The network carries nothing afterwards.
    func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            for flow in tcp.values { flow.peer.close() }
            for flow in udp.values { flow.connection.forceCancel() }
            tcp.removeAll()
            udp.removeAll()
            echoSource?.cancel()
            echoSource = nil
        }
    }

    // MARK: Frames

    private static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    private static func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    private static func word(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) << 8 | UInt16(data[data.startIndex + offset + 1])
    }
    private static func long(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(word(data, offset)) << 16 | UInt32(word(data, offset + 2))
    }

    /// The Internet checksum of `data` added to `sum`.
    static func checksum<Bytes: Sequence>(_ data: Bytes, sum initial: UInt32 = 0) -> UInt16 where Bytes.Element == UInt8 {
        var sum = initial, high = true
        for byte in data {
            sum &+= high ? UInt32(byte) << 8 : UInt32(byte)
            high.toggle()
        }
        while sum >> 16 != 0 { sum = sum & 0xFFFF + sum >> 16 }
        return ~UInt16(sum)
    }

    private static func pseudoSum(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32 {
        source >> 16 + source & 0xFFFF + destination >> 16 + destination & 0xFFFF + UInt32(proto) + UInt32(length)
    }

    private func emit(type: UInt16, _ payload: [UInt8], to mac: [UInt8]? = nil) {
        var frame: [UInt8] = []
        frame.reserveCapacity(max(60, (mac ?? guestMAC).count + Self.gatewayMAC.count + 2 + payload.count))
        frame.append(contentsOf: mac ?? guestMAC)
        frame.append(contentsOf: Self.gatewayMAC)
        frame.append(UInt8(type >> 8))
        frame.append(UInt8(type & 0xFF))
        frame.append(contentsOf: payload)
        while frame.count < 60 { frame.append(0) }
        lock.withLock { if inbound.count < Self.inboundLimit { inbound.append(frame) } }
    }

    /// An IP packet to the machine, in fragments when it is too long for one frame.
    private func emitIP(_ proto: UInt8, from source: UInt32, to destination: UInt32? = nil, _ payload: [UInt8]) {
        identification &+= 1
        var offset = 0
        repeat {
            let count = min(Self.mtuPayload, payload.count - offset)
            let more = offset + count < payload.count
            var header: [UInt8] = [0x45, 0] + Self.bytes(UInt16(20 + count)) + Self.bytes(identification)
                + Self.bytes(UInt16(offset / 8) | (more ? 0x2000 : 0)) + [64, proto, 0, 0]
                + Self.bytes(source) + Self.bytes(destination ?? guestAddress)
            header.replaceSubrange(10..<12, with: Self.bytes(Self.checksum(header)))
            emit(type: 0x0800, header + payload[offset..<offset + count])
            offset += count
        } while offset < payload.count
    }

    private func emitUDP(from source: (address: UInt32, port: UInt16), to destination: (address: UInt32, port: UInt16),
                         _ payload: [UInt8]) {
        var datagram = Self.bytes(source.port) + Self.bytes(destination.port) + Self.bytes(UInt16(8 + payload.count)) + [0, 0] + payload
        let sum = Self.checksum(datagram, sum: Self.pseudoSum(source.address, destination.address, 17, datagram.count))
        datagram.replaceSubrange(6..<8, with: Self.bytes(sum == 0 ? 0xFFFF : sum))
        emitIP(17, from: source.address, to: destination.address, datagram)
    }

    private func input(_ frame: [UInt8]) {
        guard !stopped, frame.count >= 14 else { return }
        if frame[6] & 1 == 0 { guestMAC = Array(frame[6..<12]) }
        startTimer()
        let payload = frame[14...]
        switch Self.word(frame[...], 12) {
        case 0x0806: arp(payload)
        case 0x0800: ip(payload)
        default: break
        }
    }

    // Every address but the asker's own is answered for: the gateway takes it all.
    private func arp(_ packet: ArraySlice<UInt8>) {
        guard packet.count >= 28, Self.word(packet, 0) == 1, Self.word(packet, 2) == 0x0800, Self.word(packet, 6) == 1 else { return }
        let sender = Self.long(packet, 14), target = Self.long(packet, 24)
        guard target != sender, target != 0, target != guestAddress || sender == 0 else { return }
        let base = packet.startIndex
        emit(type: 0x0806, [0, 1, 8, 0, 6, 4, 0, 2] + Self.gatewayMAC + Self.bytes(target)
             + packet[base + 8..<base + 14] + Self.bytes(sender), to: Array(packet[base + 8..<base + 14]))
    }

    private func isLocal(_ address: UInt32) -> Bool { address & Self.mask == Self.network || address == 0xFFFF_FFFF }

    private func ip(_ packet: ArraySlice<UInt8>) {
        guard packet.count >= 20, packet[packet.startIndex] >> 4 == 4 else { return }
        let headerLength = Int(packet[packet.startIndex] & 0x0F) * 4, total = Int(Self.word(packet, 2))
        guard headerLength >= 20, total >= headerLength, total <= packet.count else { return }
        // Fragments are not put together.
        guard Self.word(packet, 6) & 0x3FFF == 0 else { return }
        let source = Self.long(packet, 12), destination = Self.long(packet, 16)
        if source & Self.mask == Self.network, source != Self.gateway, source != Self.nameServer { guestAddress = source }
        let body = packet[packet.startIndex + headerLength..<packet.startIndex + total]
        switch packet[packet.startIndex + 9] {
        case 1: icmp(body, from: source, to: destination)
        case 6: tcpInput(body, from: source, to: destination)
        case 17: udpInput(body, from: source, to: destination)
        default: break
        }
    }

    // MARK: ICMP

    private func icmp(_ message: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard message.count >= 8 else { return }
        let base = message.startIndex
        switch message[base] {
        case 8 where isLocal(destination): // echo to the gateway or the name server: answered here
            var reply = [0, 0, 0, 0] + message[(base + 4)...]
            reply.replaceSubrange(2..<4, with: Self.bytes(Self.checksum(reply)))
            emitIP(1, from: destination == 0xFFFF_FFFF || destination == Self.broadcast ? Self.gateway : destination, to: source, reply)
        case 8: echo(Array(message), to: destination)
        case 17 where message.count >= 12 && isLocal(destination): // address mask request
            var reply = [18, 0, 0, 0] + message[base + 4..<base + 8] + Self.bytes(Self.mask)
            reply.replaceSubrange(2..<4, with: Self.bytes(Self.checksum(reply)))
            emitIP(1, from: Self.gateway, to: source == 0 ? 0xFFFF_FFFF : source, reply)
        default: break
        }
    }

    // An echo request for the outside goes through an unprivileged ICMP socket.
    private func echo(_ message: [UInt8], to destination: UInt32) {
        if echoSocket < 0 {
            echoSocket = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard echoSocket >= 0 else { return }
            let descriptor = echoSocket
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in
                var buffer = [UInt8](repeating: 0, count: 2048)
                let count = recv(descriptor, &buffer, buffer.count, 0)
                // The reply comes with its IP header.
                guard let self, count >= 28, buffer[0] >> 4 == 4 else { return }
                let header = Int(buffer[0] & 0x0F) * 4
                guard count >= header + 8, buffer[header] == 0 else { return }
                self.emitIP(1, from: Self.long(buffer[...], 12), Array(buffer[header..<count]))
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            echoSource = source
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = destination.bigEndian
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(echoSocket, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    // MARK: UDP

    private struct FlowKey: Hashable {
        let guestPort: UInt16
        let address: UInt32
        let port: UInt16
    }

    private final class UDPFlow: @unchecked Sendable {
        let connection: NWConnection
        var lastUsed = DispatchTime.now()
        init(_ connection: NWConnection) { self.connection = connection }
    }

    /// The Mac's side of an address the machine names: the loopback for the gateway, the
    /// Mac's name server for ours, nothing for the rest of the private network.
    private func host(for address: UInt32) -> NWEndpoint.Host? {
        if address == Self.gateway { return NWEndpoint.Host(gatewayHost) }
        if address == Self.nameServer { return NWEndpoint.Host(hostNameServer) }
        if isLocal(address) { return nil }
        return IPv4Address(Data(Self.bytes(address))).map { .ipv4($0) }
    }

    private func udpInput(_ datagram: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard datagram.count >= 8 else { return }
        let sourcePort = Self.word(datagram, 0), port = Self.word(datagram, 2)
        let length = Int(Self.word(datagram, 4))
        guard length >= 8, length <= datagram.count else { return }
        let payload = Array(datagram[datagram.startIndex + 8..<datagram.startIndex + length])
        switch port {
        case 67: return bootp(payload)
        case 520 where isLocal(destination):
            if payload.count >= 4, payload[0] == 1 { announceRoute(to: source, port: sourcePort) }
            return
        case 123 where isLocal(destination): return ntp(payload, from: (source, sourcePort), to: destination)
        case _ where NetInfoServer.ports.contains(port) && (destination == Self.gateway || destination & 0xFF == 0xFF):
            if let answer = netInfo.reply(to: payload) { emitUDP(from: (Self.gateway, port), to: (source, sourcePort), answer) }
            return
        case 53 where destination == Self.nameServer:
            if let answer = localAnswer(payload) {
                return emitUDP(from: (destination, 53), to: (source, sourcePort), answer)
            }
        default: break
        }
        let key = FlowKey(guestPort: sourcePort, address: destination, port: port)
        if let flow = udp[key] {
            flow.lastUsed = .now()
            flow.connection.send(content: Data(payload), completion: .idempotent)
            return
        }
        guard let host = host(for: destination), let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        let flow = UDPFlow(NWConnection(host: host, port: endpointPort, using: .udp))
        udp[key] = flow
        flow.connection.start(queue: queue)
        listen(flow, key)
        flow.connection.send(content: Data(payload), completion: .idempotent)
    }

    // Each answer from the Mac's side goes to the machine as coming from where it sent to.
    private func listen(_ flow: UDPFlow, _ key: FlowKey) {
        flow.connection.receiveMessage { [weak self, weak flow] data, _, _, error in
            guard let self, let flow, self.udp[key] === flow else { return }
            if let data, !data.isEmpty {
                flow.lastUsed = .now()
                self.emitUDP(from: (key.address, key.port), to: (self.guestAddress, key.guestPort), Array(data))
            }
            if error == nil { self.listen(flow, key) }
        }
    }

    // BOOTP, in the form the request has: NeXT's own vendor area, DHCP's, or neither.
    private func bootp(_ request: [UInt8]) {
        guard request.count >= 236, request[0] == 1, request[1] == 1, request[2] == 6 else { return }
        var reply = [UInt8](repeating: 0, count: 300)
        reply[0] = 2; reply[1] = 1; reply[2] = 6
        reply.replaceSubrange(4..<8, with: request[4..<8]) // transaction
        reply.replaceSubrange(16..<20, with: Self.bytes(Self.guest))
        reply.replaceSubrange(20..<24, with: Self.bytes(Self.gateway))
        reply.replaceSubrange(24..<28, with: Self.bytes(Self.gateway))
        reply.replaceSubrange(28..<44, with: request[28..<44]) // hardware address
        reply.replaceSubrange(44..<44 + Self.gatewayName.utf8.count, with: Self.gatewayName.utf8)
        reply.replaceSubrange(108..<236, with: request[108..<236]) // boot file, as asked
        let vendor = request.count >= 240 ? Array(request[236..<240]) : []
        if vendor == Array("NeXT".utf8) {
            // Version 1, opcode 0: no question for the user.
            reply.replaceSubrange(236..<241, with: Array("NeXT".utf8) + [1])
        } else if vendor == [99, 130, 83, 99] {
            // DHCP: an offer for a discover, an acknowledgement for a request.
            var type: UInt8 = 0, index = 240
            while index + 1 < request.count, request[index] != 255 {
                if request[index] == 0 { index += 1; continue }
                if request[index] == 53, index + 2 < request.count { type = request[index + 2] }
                index += 2 + Int(request[index + 1])
            }
            var options: [UInt8] = [99, 130, 83, 99]
            if type == 1 || type == 3 { options += [53, 1, type == 1 ? 2 : 5] }
            options += [54, 4] + Self.bytes(Self.gateway) + [1, 4] + Self.bytes(Self.mask)
            options += [3, 4] + Self.bytes(Self.gateway) + [6, 4] + Self.bytes(Self.nameServer)
            options += [51, 4] + Self.bytes(UInt32(86_400)) + [12, UInt8(Self.guestName.utf8.count)] + Self.guestName.utf8 + [255]
            reply.replaceSubrange(236..<236 + options.count, with: options)
        }
        emitUDP(from: (Self.gateway, 67), to: (Self.guest, 68), reply)
        routeAnnouncementDue = .now()
    }

    // RIP version 1 response with one entry: the default route, one hop away.
    private func announceRoute(to destination: UInt32 = 0xFFFF_FFFF, port: UInt16 = 520) {
        emitUDP(from: (Self.gateway, 520), to: (destination, port),
                [2, 1, 0, 0, 0, 2, 0, 0] + [UInt8](repeating: 0, count: 12) + [0, 0, 0, 1])
    }

    // The Mac's time, in the version the request has.
    private func ntp(_ request: [UInt8], from source: (UInt32, UInt16), to destination: UInt32) {
        guard request.count >= 48 else { return }
        let now = Date().timeIntervalSince1970 + 2_208_988_800
        let stamp = Self.bytes(UInt32(now)) + Self.bytes(UInt32((now - now.rounded(.down)) * 4_294_967_296))
        var reply = [UInt8](repeating: 0, count: 48)
        reply[0] = request[0] & 0x38 | 4 // server
        reply[1] = 1 // stratum
        reply[2] = request[2]
        reply[3] = 0xEC // precision
        reply.replaceSubrange(12..<16, with: Array("LOCL".utf8))
        reply.replaceSubrange(16..<24, with: stamp) // reference
        reply.replaceSubrange(24..<32, with: request[40..<48]) // originate
        reply.replaceSubrange(32..<40, with: stamp) // receive
        reply.replaceSubrange(40..<48, with: stamp) // transmit
        emitUDP(from: (isLocal(destination) && destination & 0xFF != 0xFF ? destination : Self.gateway, 123), to: source, reply)
    }

    /// The answer to a query the name server needs no one for: the address of the
    /// machine's or the gateway's name, or the name of one of the network's addresses.
    private func localAnswer(_ query: [UInt8]) -> [UInt8]? {
        guard query.count > 16, query[2] & 0xF8 == 0, Self.word(query[...], 4) == 1 else { return nil }
        var labels: [String] = [], index = 12
        while index < query.count, query[index] != 0 {
            let length = Int(query[index])
            guard length < 64, index + 1 + length < query.count else { return nil }
            labels.append(String(decoding: query[index + 1...index + length], as: UTF8.self).lowercased())
            index += 1 + length
        }
        guard index + 5 <= query.count, Self.word(query[...], index + 3) == 1 else { return nil }
        let type = Self.word(query[...], index + 1)
        let names = [Self.guestName: Self.guest, Self.gatewayName: Self.gateway]
        var data: [UInt8]?
        if type == 1, labels.count == 1, let address = names[labels[0]] {
            data = Self.bytes(address)
        } else if type == 12, labels.count == 6, labels[4] == "in-addr", labels[5] == "arpa",
                  labels[1...3] == ["2", "0", "10"], let last = UInt32(labels[0]),
                  let name = names.first(where: { $0.value == Self.network | last })?.key {
            data = [UInt8(name.utf8.count)] + name.utf8 + [0]
        }
        guard let data else { return nil }
        // The question again, then one answer that points back at its name.
        return query[0..<2] + [0x85, 0x80, 0, 1, 0, 1, 0, 0, 0, 0] + query[12..<index + 5]
            + [0xC0, 12] + Self.bytes(type) + [0, 1] + Self.bytes(UInt32(3600)) + Self.bytes(UInt16(data.count)) + data
    }

    // MARK: Timer

    private func startTimer() {
        guard timer == nil, !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = DispatchTime.now()
        if now >= routeAnnouncementDue {
            routeAnnouncementDue = now + .seconds(30)
            announceRoute()
        }
        for flow in tcp.values where flow.deadline.map({ now >= $0 }) == true { flow.timeout() }
        for (key, flow) in udp where now.uptimeNanoseconds - flow.lastUsed.uptimeNanoseconds > 120_000_000_000 {
            flow.connection.cancel()
            udp[key] = nil
        }
    }

    // MARK: TCP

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
        let sum = Self.checksum(segment, sum: Self.pseudoSum(key.address, guestAddress, 6, segment.count))
        segment[16] = UInt8(sum >> 8)
        segment[17] = UInt8(truncatingIfNeeded: sum)
        emitIP(6, from: key.address, segment)
    }

    private func tcpInput(_ segment: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
        guard segment.count >= 20 else { return }
        let base = segment.startIndex
        let key = FlowKey(guestPort: Self.word(segment, 0), address: destination, port: Self.word(segment, 2))
        let sequence = Self.long(segment, 4), acknowledgement = Self.long(segment, 8)
        let offset = Int(segment[base + 12] >> 4) * 4, flags = segment[base + 13]
        guard offset >= 20, offset <= segment.count else { return }
        let payload = segment[(base + offset)...]
        if let flow = tcp[key] {
            // A new connection from the same port: the machine has forgotten the old one.
            if flags & Self.syn != 0, flags & Self.ack == 0, flow.state == .established || flow.state == .closed {
                flow.close(reset: false)
            } else {
                return flow.input(sequence: sequence, acknowledgement: acknowledgement, flags: flags,
                                  window: Self.word(segment, 14), payload)
            }
        }
        guard flags & Self.rst == 0 else { return }
        var peer: (any StreamPeer)?
        if flags & (Self.syn | Self.ack) == Self.syn {
            if destination == Self.gateway, let make = services[key.port] {
                peer = ServicePeer(make())
            } else if let host = host(for: destination), let port = NWEndpoint.Port(rawValue: key.port) {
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
            if segment[index] == 2, index + 3 < base + offset { segmentSize = Int(Self.word(segment, index - base + 2)) }
            index += max(2, Int(segment[index + 1]))
        }
        let flow = TCPFlow(network: self, key: key, peer: peer, initialSequence: sequence,
                           segmentSize: min(max(segmentSize, 64), 1460), window: Int(Self.word(segment, 14)))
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
    private final class NetInfoConnection: GuestService {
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
        unowned let network: UserNetwork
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

        init(network: UserNetwork, key: FlowKey, peer: any StreamPeer, initialSequence: UInt32, segmentSize: Int, window: Int) {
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
            peer.open(on: network.queue) { [weak self] ready in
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
            emit(sequence: initialSequence, flags: UserNetwork.syn | UserNetwork.ack, options: [2, 4] + UserNetwork.bytes(UInt16(1460)))
            deadline = .now() + interval
        }

        private func difference(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

        func input(sequence: UInt32, acknowledgement: UInt32, flags: UInt8, window: UInt16, _ payload: ArraySlice<UInt8>) {
            if flags & UserNetwork.rst != 0 { return close(reset: false) }
            switch state {
            case .connecting, .closed: return
            case .opening:
                if flags & UserNetwork.syn != 0 { return sendOpening() }
                guard flags & UserNetwork.ack != 0, acknowledgement == initialSequence &+ 1 else { return }
                state = .established
                sendUnacknowledged = acknowledgement
                sendNext = acknowledgement
                sendHighest = acknowledgement
                deadline = nil
                retransmissions = 0
            case .established: break
            }
            if flags & UserNetwork.ack != 0 {
                acknowledged(acknowledgement, window: Int(window), plain: payload.isEmpty && flags & UserNetwork.fin == 0)
            }
            guard state == .established else { return }
            if sequence == receiveNext {
                if !payload.isEmpty, !guestFinished {
                    receiveNext &+= UInt32(payload.count)
                    write(Data(payload), final: false)
                }
                if flags & UserNetwork.fin != 0, !guestFinished {
                    guestFinished = true
                    receiveNext &+= 1
                    write(nil, final: true)
                }
                if !payload.isEmpty || flags & UserNetwork.fin != 0 { emit(sequence: sendNext, flags: UserNetwork.ack) }
            } else if !payload.isEmpty || flags & UserNetwork.fin != 0 {
                // Out of order, or again: say what is expected.
                emit(sequence: sendNext, flags: UserNetwork.ack)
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
                    self.emit(sequence: self.sendNext, flags: UserNetwork.ack)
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
                emit(sequence: sendNext, flags: UserNetwork.ack | (offset + count == buffer.count ? UserNetwork.psh : 0),
                     buffer[buffer.startIndex + offset..<buffer.startIndex + offset + count])
                sendNext &+= UInt32(count)
                offset += count
            }
            if offset == buffer.count, hostFinished, !finishSent {
                emit(sequence: sendNext, flags: UserNetwork.fin | UserNetwork.ack)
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
                                flags: UserNetwork.rst | UserNetwork.ack, window: 0)
            }
            state = .closed
            deadline = nil
            peer.close()
            if network.tcp[key] === self { network.tcp[key] = nil }
        }
    }
}
