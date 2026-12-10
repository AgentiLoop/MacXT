// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import MB8795Ethernet
import Foundation
import Network

/// One connection from the machine to a service of this program: a TCP connection to a
/// port of the gateway address that `UserNetwork.addService` has given to it.
public protocol GuestService: AnyObject {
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
public final class UserNetwork: NetworkAttachment, @unchecked Sendable {
    static let network: UInt32 = 0x0A00_0200, mask: UInt32 = 0xFFFF_FF00
    static let gateway = network | 2, nameServer = network | 3, guest = network | 15
    static let broadcast = network | 0xFF
    static let gatewayMAC: [UInt8] = [0x52, 0x54, 0x00, 0x12, 0x35, 0x02]
    /// The names the name server knows by itself: the machine's and the gateway's.
    static let guestName = "next", gatewayName = "mac"
    // The most a frame carries after its Ethernet and IP headers.
    private static let mtuPayload = 1480
    private static let inboundLimit = 512

    let queue = DispatchQueue(label: "MacXT network")
    private let lock = NSLock()
    // Frames for the machine, oldest first.
    private var inbound: ArraySlice<[UInt8]> = []

    // Everything below is used on `queue` only.
    private var guestMAC = [UInt8](repeating: 0xFF, count: 6)
    var guestAddress = UserNetwork.guest
    private var identification: UInt16 = 1
    private lazy var tcp = UserTCP(network: self)
    private var udp: [FlowKey: UDPFlow] = [:]
    // What listens on the gateway's TCP ports in this program; the rest are the Mac's.
    var services: [UInt16: @Sendable () -> any GuestService] = [:]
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
    public var counts: (sent: Int, received: Int) { lock.withLock { (sentCount, receivedCount) } }
    private var sentCount = 0, receivedCount = 0

    /// `nameServer` is the Mac's name server (its first, from /etc/resolv.conf, if nil)
    /// and `gatewayHost` what the gateway address stands for.
    public init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1") {
        hostNameServer = nameServer ?? Self.systemNameServer() ?? "1.1.1.1"
        self.gatewayHost = gatewayHost
        let netInfo = netInfo
        for port in NetInfoServer.ports { services[port] = { UserTCP.NetInfoConnection(netInfo) } }
    }

    /// Gives TCP port `port` of the gateway address to this program: each connection the
    /// machine makes to it gets a service from `make`. Its calls come on one queue.
    public func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService) {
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

    public func transmit(_ frame: [UInt8]) {
        lock.withLock { sentCount += 1 }
        queue.async { self.input(frame) }
    }

    public func receive() -> [UInt8]? {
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
    public func settle() { queue.sync {} }

    /// Closes every connection. The network carries nothing afterwards.
    public func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            tcp.stop()
            for flow in udp.values { flow.connection.forceCancel() }
            udp.removeAll()
            echoSource?.cancel()
            echoSource = nil
        }
    }

    // MARK: Frames

    static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    static func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    static func word(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) << 8 | UInt16(data[data.startIndex + offset + 1])
    }
    static func long(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt32 {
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

    static func pseudoSum(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32 {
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
    func emitIP(_ proto: UInt8, from source: UInt32, to destination: UInt32? = nil, _ payload: [UInt8]) {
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
        case 6: tcp.input(body, from: source, to: destination)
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

    struct FlowKey: Hashable {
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
    func host(for address: UInt32) -> NWEndpoint.Host? {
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

    // RFC 951 packet fields; RFC 2132 option encoding. Addresses and the NeXT
    // vendor reply are retained guest-compatibility policy, not protocol mandates.
    private func bootp(_ request: [UInt8]) {
        guard request.count >= 236, request[0...2].elementsEqual([1, 1, 6]) else { return }
        var vendor: [UInt8] = []
        let cookie = Array(request.dropFirst(236).prefix(4))
        if cookie == Array("NeXT".utf8) {
            vendor = cookie + [1] // Version 1, opcode 0: no interactive question.
        } else if cookie == [99, 130, 83, 99] {
            var message: UInt8 = 0
            var cursor = 240
            while cursor < request.count {
                let tag = request[cursor]
                cursor += 1
                if tag == 255 { break }
                if tag == 0 { continue }
                guard cursor < request.count else { return }
                let count = Int(request[cursor])
                cursor += 1
                guard count <= request.count - cursor else { return }
                if tag == 53 {
                    guard count == 1 else { return }
                    message = request[cursor]
                }
                cursor += count
            }
            vendor = cookie
            if message == 1 || message == 3 { vendor += [53, 1, message == 1 ? 2 : 5] }
            let options: [(UInt8, [UInt8])] = [
                (54, Self.bytes(Self.gateway)), (1, Self.bytes(Self.mask)),
                (3, Self.bytes(Self.gateway)), (6, Self.bytes(Self.nameServer)),
                (51, Self.bytes(UInt32(86_400))), (12, Array(Self.guestName.utf8))
            ]
            for (tag, bytes) in options { vendor += [tag, UInt8(bytes.count)] + bytes }
            vendor.append(255)
        }
        var reply = [UInt8](repeating: 0, count: max(300, 236 + vendor.count))
        reply.replaceSubrange(0..<3, with: [2, 1, 6])
        for field in [4..<8, 28..<44, 108..<236] {
            reply.replaceSubrange(field, with: request[field])
        }
        for (offset, address) in [(16, Self.guest), (20, Self.gateway), (24, Self.gateway)] {
            reply.replaceSubrange(offset..<offset + 4, with: Self.bytes(address))
        }
        reply.replaceSubrange(44..<44 + Self.gatewayName.utf8.count, with: Self.gatewayName.utf8)
        reply.replaceSubrange(236..<236 + vendor.count, with: vendor)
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
        tcp.tick(now)
        for (key, flow) in udp where now.uptimeNanoseconds - flow.lastUsed.uptimeNanoseconds > 120_000_000_000 {
            flow.connection.cancel()
            udp[key] = nil
        }
    }

}
