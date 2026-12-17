import MB8795Ethernet
import Foundation
import Network

/// A server living inside the emulator, reached by the guest at a gateway TCP port.
/// All four calls arrive on the network's serial queue.
public protocol GuestService: AnyObject {
    /// The guest connected. `send` queues bytes for the guest; `close` ends the connection
    /// once they have been delivered. Both may be called from any thread.
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    /// Bytes from the guest, in order.
    func received(_ data: Data)
    /// The guest has acknowledged everything sent so far.
    func drained()
    /// The guest closed the connection, or it is gone.
    func closed()
}

/// A private 10.0.2.0/24 network behind a NAT that is this Mac, needing no privileges.
///
/// The gateway (10.0.2.2) answers ARP, ping, BOOTP/DHCP, RIP, NTP, NetInfo and the names
/// "next" and "mac" itself; the guest's other TCP connections and UDP datagrams leave through
/// ordinary host sockets. Frames are handled on a serial queue.
public final class UserNetwork: NetworkAttachment, @unchecked Sendable {
    // The network's fixed plan.
    static let network: UInt32 = 0x0A00_0200, mask: UInt32 = 0xFFFF_FF00
    static let gateway = network | 2, nameServer = network | 3, guest = network | 15, broadcast = network | 0xFF
    static let gatewayMAC: [UInt8] = [0x52, 0x54, 0x00, 0x12, 0x35, 0x02]
    static let guestName = "next", gatewayName = "mac"

    struct FlowKey: Hashable {
        let guestPort: UInt16
        let address: UInt32
        let port: UInt16
    }

    let queue = DispatchQueue(label: "MacXT network")

    // Shared with any thread, under `lock`.
    private let lock = NSLock()
    /// Frames for the guest from `toGuestHead` on: taking one advances the head instead of
    /// shifting every queued frame down (`removeFirst`).
    private var toGuest: [[UInt8]] = []
    private var toGuestHead = 0
    private var sentCount = 0, receivedCount = 0

    // Owned by `queue`.
    var guestAddress = UserNetwork.guest
    var services: [UInt16: @Sendable () -> any GuestService] = [:]
    private var guestMAC: [UInt8] = Array(repeating: 0xFF, count: 6)
    private var identification: UInt16 = 1
    private lazy var tcp = UserTCP(network: self)
    private var datagrams: [FlowKey: Datagrams] = [:]
    private let netInfo = NetInfoServer(machine: UserNetwork.guestName, address: UserNetwork.guest,
                                        gatewayName: UserNetwork.gatewayName, gateway: UserNetwork.gateway,
                                        nameServer: UserNetwork.nameServer)
    private var timer: DispatchSourceTimer?
    private var routeDue = DispatchTime.now()
    private var pings: DispatchSourceRead?
    private var stopped = false

    private let gatewayHost: String
    private let hostNameServer: String

    /// A UDP conversation the guest started with something outside.
    private final class Datagrams: @unchecked Sendable {
        let connection: NWConnection
        var lastUsed = DispatchTime.now()
        init(_ connection: NWConnection) { self.connection = connection }
    }

    public init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1") {
        self.gatewayHost = gatewayHost
        hostNameServer = nameServer ?? Self.systemNameServer() ?? "1.1.1.1"
        let server = netInfo
        for port in NetInfoServer.ports { services[port] = { UserTCP.NetInfoConnection(server) } }
    }

    deinit { stop() }

    /// The host's own name server, from /etc/resolv.conf.
    static func systemNameServer() -> String? {
        guard let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if words.count >= 2 && words[0] == "nameserver" { return String(words[1]) }
        }
        return nil
    }

    // MARK: Public interface

    public func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService) {
        queue.sync { services[port] = make }
    }

    public var counts: (sent: Int, received: Int) { lock.withLock { (sentCount, receivedCount) } }

    public func transmit(_ frame: [UInt8]) {
        lock.withLock { sentCount += 1 }
        queue.async { self.frameFromGuest(frame) }
    }

    public func receive() -> [UInt8]? {
        lock.withLock {
            guard toGuestHead < toGuest.count else { return nil }
            receivedCount += 1
            let frame = toGuest[toGuestHead]
            toGuestHead += 1
            // Compact once in a while (amortised O(1)), so taken frames are not kept alive.
            if toGuestHead == toGuest.count || toGuestHead >= 256 {
                toGuest.removeFirst(toGuestHead)
                toGuestHead = 0
            }
            return frame
        }
    }

    /// Returns when every frame transmitted so far has been handled.
    public func settle() { queue.sync {} }

    public func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            tcp.stop()
            datagrams.values.forEach { $0.connection.forceCancel() }
            datagrams.removeAll()
            pings?.cancel()
            pings = nil
        }
    }

    // MARK: Wire helpers

    static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)] }
    static func bytes(_ value: UInt32) -> [UInt8] { bytes(UInt16(value >> 16)) + bytes(UInt16(truncatingIfNeeded: value)) }

    /// Big-endian fields at offsets from the start of the slice.
    static func word(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt16 {
        let at = data.startIndex + offset
        return UInt16(data[at]) << 8 | UInt16(data[at + 1])
    }

    static func long(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(word(data, offset)) << 16 | UInt32(word(data, offset + 2))
    }

    /// The Internet checksum of `data` added onto `initial`.
    static func checksum<Bytes: Sequence>(_ data: Bytes, sum initial: UInt32 = 0) -> UInt16 where Bytes.Element == UInt8 {
        // Arrays and slices: whole 16-bit words straight from memory into a wide sum, which
        // the compiler vectorizes; the end-around carries are folded in once at the end.
        if let fast = data.withContiguousStorageIfAvailable({ bytes -> UInt16 in
            let raw = UnsafeRawBufferPointer(bytes)
            var wide = UInt64(initial)
            let pairs = raw.count / 2
            for i in 0..<pairs { wide &+= UInt64(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self))) }
            if raw.count & 1 == 1 { wide &+= UInt64(raw[raw.count - 1]) << 8 }
            while wide > 0xFFFF { wide = (wide & 0xFFFF) + (wide >> 16) }
            return ~UInt16(wide)
        }) {
            return fast
        }
        var sum = (initial & 0xFFFF) + (initial >> 16)
        var iterator = data.makeIterator()
        while let high = iterator.next() {
            let word = UInt32(high) << 8 | UInt32(iterator.next() ?? 0)
            sum += word
            // Bound the accumulator after every word, regardless of sequence length.
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    static func pseudoSum(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32 {
        // Summed directly: no array is built for every packet.
        (source >> 16) + (source & 0xFFFF) + (destination >> 16) + (destination & 0xFFFF) + UInt32(proto) + UInt32(length)
    }

    private static func isLocal(_ address: UInt32) -> Bool { address & mask == network || address == 0xFFFF_FFFF }

    private static func put(_ value: UInt16, into data: inout [UInt8], at offset: Int) {
        data.replaceSubrange(offset..<offset + 2, with: bytes(value))
    }

    // MARK: Frames to the guest

    private func emitFrame<Bytes: Collection>(_ type: UInt16, to mac: [UInt8]? = nil,
                                               header: [UInt8] = [], _ payload: Bytes) where Bytes.Element == UInt8 {
        var frame = mac ?? guestMAC
        frame.reserveCapacity(max(60, 14 + header.count + payload.count))
        frame.append(contentsOf: Self.gatewayMAC)
        frame.append(contentsOf: Self.bytes(type))
        frame.append(contentsOf: header)
        frame.append(contentsOf: payload)
        if frame.count < 60 { frame += repeatElement(0, count: 60 - frame.count) }
        lock.withLock { if toGuest.count - toGuestHead < 512 { toGuest.append(frame) } }
    }

    func emitIP(_ proto: UInt8, from source: UInt32, to destination: UInt32? = nil, _ payload: [UInt8]) {
        identification &+= 1
        let target = destination ?? guestAddress
        var start = 0
        repeat {
            let piece = payload[start..<min(payload.count, start + 1480)]
            let more = piece.endIndex < payload.count
            var header: [UInt8] = [0x45, 0] + Self.bytes(UInt16(20 + piece.count)) + Self.bytes(identification)
            header += Self.bytes(UInt16(start / 8) | (more ? 0x2000 : 0)) + [64, proto, 0, 0]
            header += Self.bytes(source) + Self.bytes(target)
            Self.put(Self.checksum(header), into: &header, at: 10)
            emitFrame(0x0800, header: header, piece)
            start = piece.endIndex
        } while start < payload.count
    }

    private func emitUDP(from source: (UInt32, UInt16), to destination: (UInt32, UInt16), _ payload: [UInt8]) {
        var datagram = Self.bytes(source.1) + Self.bytes(destination.1) + Self.bytes(UInt16(8 + payload.count)) + [0, 0] + payload
        let sum = Self.checksum(datagram, sum: Self.pseudoSum(source.0, destination.0, 17, datagram.count))
        Self.put(sum == 0 ? 0xFFFF : sum, into: &datagram, at: 6)
        emitIP(17, from: source.0, to: destination.0, datagram)
    }

    // MARK: Frames from the guest

    private func frameFromGuest(_ frame: [UInt8]) {
        guard !stopped, frame.count >= 14 else { return }
        if frame[6] & 1 == 0 { guestMAC = Array(frame[6..<12]) }
        if timer == nil { startTimer() }
        switch Self.word(frame[...], 12) {
        case 0x0806: arp(frame.dropFirst(14))
        case 0x0800: ip(frame.dropFirst(14))
        default: break
        }
    }

    private func arp(_ packet: ArraySlice<UInt8>) {
        guard packet.count >= 28, Self.word(packet, 0) == 1, Self.word(packet, 2) == 0x0800, Self.word(packet, 6) == 1 else { return }
        let sender = Self.long(packet, 14), target = Self.long(packet, 24)
        guard target != sender, target != 0, !(target == guestAddress && sender != 0) else { return }
        let requester = Array(packet.dropFirst(8).prefix(6))
        // Everyone else on the wire is the gateway.
        emitFrame(0x0806, to: requester, [0, 1, 8, 0, 6, 4, 0, 2] + Self.gatewayMAC + Self.bytes(target) + requester + Self.bytes(sender))
    }

    private func ip(_ packet: ArraySlice<UInt8>) {
        guard packet.count >= 20, packet[packet.startIndex] >> 4 == 4 else { return }
        let headerLength = Int(packet[packet.startIndex] & 0xF) * 4, total = Int(Self.word(packet, 2))
        guard headerLength >= 20, headerLength <= total, total <= packet.count,
              Self.word(packet, 6) & 0x3FFF == 0 else { return }       // no fragments
        let source = Self.long(packet, 12), destination = Self.long(packet, 16)
        if source & Self.mask == Self.network && source != Self.gateway && source != Self.nameServer {
            guestAddress = source
        }
        let body = packet.dropFirst(headerLength).prefix(total - headerLength)
        switch packet[packet.startIndex + 9] {
        case 1: icmp(Array(body), from: source, to: destination)
        case 6: tcp.input(body, from: source, to: destination)
        case 17: udp(body, from: source, to: destination)
        default: break
        }
    }

    // MARK: ICMP

    private func icmp(_ message: [UInt8], from source: UInt32, to destination: UInt32) {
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
    private func ping(_ message: [UInt8], _ destination: UInt32) {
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

    private func pingReplies(_ socket: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = recv(socket, &buffer, buffer.count, 0)
        guard count >= 28, buffer[0] >> 4 == 4 else { return }
        let headerLength = Int(buffer[0] & 0xF) * 4
        guard count >= headerLength + 8, buffer[headerLength] == 0 else { return }
        emitIP(1, from: Self.long(buffer[...], 12), Array(buffer[headerLength..<count]))
    }

    // MARK: UDP

    private func udp(_ datagram: ArraySlice<UInt8>, from source: UInt32, to destination: UInt32) {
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

    private func forward(_ payload: [UInt8], from guestPort: UInt16, to destination: UInt32, _ port: UInt16) {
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

    private func listen(_ flow: Datagrams, _ key: FlowKey) {
        flow.connection.receiveMessage { [weak self, weak flow] data, _, _, error in
            guard let self, let flow else { return }
            if let data, !data.isEmpty, self.datagrams[key] === flow {
                flow.lastUsed = .now()
                self.emitUDP(from: (key.address, key.port), to: (self.guestAddress, key.guestPort), Array(data))
            }
            if error == nil { self.listen(flow, key) }
        }
    }

    // MARK: Gateway services over UDP

    /// BOOTP for NeXTSTEP (the "NeXT" vendor area) and the DHCP that later systems speak.
    private func bootp(_ request: [UInt8]) {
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
            let options: [(UInt8, [UInt8])] = [
                (54, Self.bytes(Self.gateway)), (1, Self.bytes(Self.mask)), (3, Self.bytes(Self.gateway)),
                (6, Self.bytes(Self.nameServer)), (51, Self.bytes(UInt32(86_400))), (12, Array(Self.guestName.utf8)),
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
    private static func dhcpMessageType(_ request: [UInt8]) -> UInt8? {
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
    private func announceRoute(to destination: (UInt32, UInt16) = (0xFFFF_FFFF, 520)) {
        let entry: [UInt8] = [0, 2, 0, 0] + Array(repeating: 0, count: 12) + [0, 0, 0, 1]
        emitUDP(from: (Self.gateway, 520), to: destination, [2, 1, 0, 0] + entry)
    }

    /// NTP, as a stratum 1 server whose clock is the host's.
    private func timeOfDay(_ request: [UInt8], asked destination: UInt32, by sender: (UInt32, UInt16)) {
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
            guard labels.count == 6, Array(labels[1...]) == ["2", "0", "10", "in-addr", "arpa"],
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

    // MARK: Time

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = DispatchTime.now()
        if now >= routeDue {
            routeDue = now + .seconds(30)
            announceRoute()
        }
        tcp.tick(now)
        let stale = now - .seconds(120)
        for (key, flow) in datagrams where flow.lastUsed < stale {
            flow.connection.cancel()
            datagrams[key] = nil
        }
    }
}
