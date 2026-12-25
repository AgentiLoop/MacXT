import MB8795Ethernet
import UserModeNetwork
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine
@testable import UserModeNetwork

private typealias UserNetwork = UserModeNetwork.UserNetwork
private typealias GuestService = UserModeNetwork.GuestService

private let guestMAC: [UInt8] = [0x00, 0x00, 0x0F, 0x12, 0x34, 0x56]

private func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
private func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
private func word(_ data: [UInt8], _ offset: Int) -> UInt16 { UInt16(data[offset]) << 8 | UInt16(data[offset + 1]) }
private func long(_ data: [UInt8], _ offset: Int) -> UInt32 { UInt32(word(data, offset)) << 16 | UInt32(word(data, offset + 2)) }

private func frame(type: UInt16, to mac: [UInt8] = UserNetwork.gatewayMAC, _ payload: [UInt8]) -> [UInt8] {
    mac + guestMAC + bytes(type) + payload
}

private func ipFrame(_ proto: UInt8, from source: UInt32 = UserNetwork.guest, to destination: UInt32, _ payload: [UInt8]) -> [UInt8] {
    var header: [UInt8] = [0x45, 0] + bytes(UInt16(20 + payload.count)) + [0, 1, 0, 0, 64, proto, 0, 0] + bytes(source) + bytes(destination)
    header.replaceSubrange(10..<12, with: bytes(UserNetwork.checksum(header)))
    return frame(type: 0x0800, header + payload)
}

private func udpFrame(from source: UInt32 = UserNetwork.guest, port sourcePort: UInt16, to destination: UInt32, port: UInt16,
                      _ payload: [UInt8]) -> [UInt8] {
    ipFrame(17, from: source, to: destination, bytes(sourcePort) + bytes(port) + bytes(UInt16(8 + payload.count)) + [0, 0] + payload)
}

/// What a frame from the network holds, once its checksums have been found right.
private struct Packet {
    var proto: UInt8 = 0
    var source: UInt32 = 0, destination: UInt32 = 0
    var body: [UInt8] = []
    var udpPayload: [UInt8] { Array(body[8..<Int(word(body, 4))]) }
    var sourcePort: UInt16 { word(body, 0) }
    var destinationPort: UInt16 { word(body, 2) }

    init?(_ frame: [UInt8]) throws {
        guard word(frame, 12) == 0x0800 else { return nil }
        let header = Array(frame[14..<34])
        try #require(UserNetwork.checksum(header) == 0)
        proto = header[9]
        source = long(header, 12)
        destination = long(header, 16)
        body = Array(frame[34..<14 + Int(word(header, 2))])
        var pseudo = source >> 16 + source & 0xFFFF + destination >> 16 + destination & 0xFFFF
        pseudo += UInt32(proto) + UInt32(body.count)
        if proto == 6 || proto == 17 { try #require(UserNetwork.checksum(body, sum: pseudo) == 0) }
        if proto == 1 { try #require(UserNetwork.checksum(body) == 0) }
    }
}

/// The next frame from the network, waiting up to `seconds` for one.
private func next(_ network: UserNetwork, within seconds: Double = 0) -> [UInt8]? {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        network.settle()
        if let frame = network.receive() { return frame }
        if seconds > 0 { Thread.sleep(forTimeInterval: 0.002) }
    } while Date() < deadline
    return nil
}

/// The next packet of `proto`, passing over the route announcements that come by themselves.
private func nextPacket(_ network: UserNetwork, _ proto: UInt8, port: UInt16? = nil, within seconds: Double = 0) throws -> Packet? {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        while let frame = next(network) {
            if let packet = try Packet(frame), packet.proto == proto, port == nil || packet.sourcePort == port { return packet }
        }
        if seconds > 0 { Thread.sleep(forTimeInterval: 0.002) }
    } while Date() < deadline
    return nil
}

@Test func networkAnswersARPForEveryAddressButTheAskers() throws {
    let network = UserNetwork()
    func request(sender: UInt32, target: UInt32) -> [UInt8] {
        frame(type: 0x0806, to: [UInt8](repeating: 0xFF, count: 6),
              [0, 1, 8, 0, 6, 4, 0, 1] + guestMAC + bytes(sender) + [0, 0, 0, 0, 0, 0] + bytes(target))
    }
    network.transmit(request(sender: UserNetwork.guest, target: UserNetwork.gateway))
    var reply: [UInt8]?
    while let frame = next(network) { if word(frame, 12) == 0x0806 { reply = frame } }
    let answer = try #require(reply)
    #expect(answer.count == 60 && Array(answer[0..<6]) == guestMAC && Array(answer[6..<12]) == UserNetwork.gatewayMAC)
    #expect(Array(answer[14..<42]) == [0, 1, 8, 0, 6, 4, 0, 2] + UserNetwork.gatewayMAC + bytes(UserNetwork.gateway)
            + guestMAC + bytes(UserNetwork.guest))
    // Its own address (an announcement) is not answered; any other one is.
    network.transmit(request(sender: UserNetwork.guest, target: UserNetwork.guest))
    network.transmit(request(sender: UserNetwork.guest, target: 0x0808_0808))
    var targets: [UInt32] = []
    while let frame = next(network) { if word(frame, 12) == 0x0806 { targets.append(long(frame, 28)) } }
    #expect(targets == [0x0808_0808])
    #expect(network.counts.sent == 3)
}

@Test func networkInboundQueuePreservesOrderAndCapacityAcrossRefills() throws {
    let network = UserNetwork()
    defer { network.stop() }
    func send(_ identifier: Int) {
        let target = UInt32(0x0808_0000) + UInt32(identifier)
        network.transmit(frame(type: 0x0806,
            [0, 1, 8, 0, 6, 4, 0, 1] + guestMAC + bytes(UserNetwork.guest)
            + [0, 0, 0, 0, 0, 0] + bytes(target)))
    }
    func take(_ identifier: Int) throws {
        let reply = try #require(network.receive())
        try #require(reply.count >= 42)
        #expect(word(reply, 12) == 0x0806)
        #expect(long(reply, 28) == UInt32(0x0808_0000) + UInt32(identifier))
    }
    // Consume the initial route announcement before testing the queue's capacity.
    send(0)
    _ = try #require(try nextPacket(network, 17, port: 520, within: 2))
    while next(network) != nil {}
    let received = network.counts.received
    #expect(network.receive() == nil)
    for identifier in 1...513 { send(identifier) }
    network.settle()
    for identifier in 1...256 { try take(identifier) }
    for identifier in 514...769 { send(identifier) }
    network.settle()
    for identifier in 257...512 { try take(identifier) }
    for identifier in 514...769 { try take(identifier) }
    #expect(network.receive() == nil)
    #expect(network.counts.received == received + 768)
    send(770)
    network.settle()
    try take(770)
    #expect(network.receive() == nil)
    #expect(network.counts.received == received + 769)
}

@Test func networkConfiguresTheMachineByBOOTP() throws {
    let network = UserNetwork()
    var request = [UInt8](repeating: 0, count: 300)
    request.replaceSubrange(0..<8, with: [1, 1, 6, 0, 0xDE, 0xAD, 0xBE, 0xEF])
    request.replaceSubrange(28..<34, with: guestMAC)
    request.replaceSubrange(108..<112, with: Array("mach".utf8))
    request.replaceSubrange(236..<241, with: Array("NeXT".utf8) + [1])
    network.transmit(udpFrame(from: 0, port: 68, to: 0xFFFF_FFFF, port: 67, request))
    let packet = try #require(try nextPacket(network, 17, port: 67))
    // The guest does not know its address yet: the answer goes to everyone.
    #expect(packet.source == UserNetwork.gateway && packet.destination == 0xFFFF_FFFF && packet.destinationPort == 68)
    let reply = packet.udpPayload
    #expect(reply.count == 300 && Array(reply[0..<8]) == [2, 1, 6, 0, 0xDE, 0xAD, 0xBE, 0xEF])
    // The guest's address and the server's; the rest of the request comes back as it was.
    #expect(long(reply, 16) == UserNetwork.guest && long(reply, 20) == UserNetwork.gateway && long(reply, 24) == 0)
    #expect(Array(reply[28..<34]) == guestMAC && Array(reply[44..<48]) == [0, 0, 0, 0])
    #expect(Array(reply[108..<113]) == Array("mach".utf8) + [0])
    // NeXT's vendor area: its magic number, and zero for "no question to the user".
    #expect(Array(reply[236..<243]) == Array("NeXT".utf8) + [0, 0, 0])
    // The default route is announced right after: RIP version 1, 0.0.0.0, one hop.
    let route = try #require(try nextPacket(network, 17, port: 520, within: 2))
    #expect(route.destination == 0xFFFF_FFFF && route.destinationPort == 520)
    #expect(route.udpPayload == [2, 1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])

    // RFC 1048's vendor area: the mask, the gateway, the name server and the guest's name.
    request.replaceSubrange(236..<244, with: [99, 130, 83, 99, 53, 1, 1, 255])
    network.transmit(udpFrame(from: 0, port: 68, to: 0xFFFF_FFFF, port: 67, request))
    let fields = try #require(try nextPacket(network, 17, port: 67)).udpPayload
    #expect(Array(fields[236..<265]) == [99, 130, 83, 99] + [1, 4, 255, 255, 255, 0] + [3, 4] + bytes(UserNetwork.gateway)
            + [6, 4] + bytes(UserNetwork.nameServer) + [12, 4] + Array("next".utf8) + [255])
    // A request from a router asking is answered too.
    network.transmit(udpFrame(port: 520, to: UserNetwork.broadcast, port: 520, [1, 1, 0, 0] + [UInt8](repeating: 0, count: 20)))
    // (The routes announced after the two answers go to everyone and may come before it.)
    var asked = try #require(try nextPacket(network, 17, port: 520))
    while asked.destination == 0xFFFF_FFFF { asked = try #require(try nextPacket(network, 17, port: 520)) }
    #expect(asked.destination == UserNetwork.guest && asked.udpPayload.last == 1)
}

@Test func networkConfigurationPolicyAndVendorArea() throws {
    #expect(UserNetwork.network == 0x0A07_0400 && UserNetwork.mask == 0xFFFF_FF00)
    #expect(UserNetwork.gateway == 0x0A07_0401 && UserNetwork.nameServer == 0x0A07_0435)
    #expect(UserNetwork.guest == 0x0A07_0414 && UserNetwork.broadcast == 0x0A07_04FF)
    #expect(UserNetwork.gatewayMAC == [0x02, 0x4D, 0x58, 0x54, 0, 1])
    let network = UserNetwork()
    defer { network.stop() }
    var request = [UInt8](repeating: 0, count: 236)
    request[0] = 1; request[1] = 1; request[2] = 6
    request.replaceSubrange(4..<8, with: [0x12, 0x34, 0x56, 0x78])
    request.replaceSubrange(28..<34, with: guestMAC)
    // What follows the magic number in a request is not looked at.
    request += [99, 130, 83, 99, 0, 0, 200, 2, 9, 8, 53, 1, 1, 255, 53, 1, 3]
    network.transmit(udpFrame(from: 0, port: 68, to: 0xFFFF_FFFF, port: 67, request))
    let reply = try #require(try nextPacket(network, 17, port: 67)).udpPayload
    #expect(Array(reply[4..<8]) == [0x12, 0x34, 0x56, 0x78])
    #expect(Array(reply[236..<242]) == [99, 130, 83, 99, 1, 4])
    #expect(long(reply, 242) == 0xFFFF_FF00)
    #expect(long(reply, 248) == 0x0A07_0401)
    #expect(long(reply, 254) == 0x0A07_0435)
    #expect(Array(reply[258..<265]) == [12, 4] + Array("next".utf8) + [255] && reply.count == 300)
}

/// A request with no vendor area at all, or with one that is neither kind, is answered without one.
@Test func networkAnswersBootRequestsWithoutAVendorArea() throws {
    let network = UserNetwork()
    defer { network.stop() }
    var header = [UInt8](repeating: 0, count: 236)
    header[0] = 1; header[1] = 1; header[2] = 6
    header.replaceSubrange(28..<34, with: guestMAC)
    for vendor: [UInt8] in [[], [1, 2, 3, 4, 5, 6]] {
        network.transmit(udpFrame(from: 0, port: 68, to: 0xFFFF_FFFF, port: 67, header + vendor))
        let reply = try #require(try nextPacket(network, 17, port: 67)).udpPayload
        #expect(reply.count == 300 && long(reply, 16) == UserNetwork.guest)
        #expect(Array(reply[236..<244]) == Array((vendor.prefix(4) + [UInt8](repeating: 0, count: 8)).prefix(8)))
    }
    // What is no request is not answered.
    header[0] = 2
    network.transmit(udpFrame(from: 0, port: 68, to: 0xFFFF_FFFF, port: 67, header))
    #expect(try nextPacket(network, 17, port: 67) == nil)
}

@Test func networkGatewayAnswersEchoMaskAndTime() throws {
    let network = UserNetwork()
    // Echo to the gateway and to the name server.
    for target in [UserNetwork.gateway, UserNetwork.nameServer] {
        var echo: [UInt8] = [8, 0, 0, 0, 0x12, 0x34, 0, 7] + Array("abcdefgh".utf8)
        echo.replaceSubrange(2..<4, with: bytes(UserNetwork.checksum(echo)))
        network.transmit(ipFrame(1, to: target, echo))
        let reply = try #require(try nextPacket(network, 1))
        #expect(reply.source == target && reply.destination == UserNetwork.guest)
        #expect(reply.body[0] == 0 && Array(reply.body[4...]) == Array(echo[4...]))
    }
    // The address mask, asked by broadcast from a machine that has no address yet.
    var mask: [UInt8] = [17, 0, 0, 0, 0, 1, 0, 2, 0, 0, 0, 0]
    mask.replaceSubrange(2..<4, with: bytes(UserNetwork.checksum(mask)))
    network.transmit(ipFrame(1, to: 0xFFFF_FFFF, mask))
    let reply = try #require(try nextPacket(network, 1))
    #expect(reply.source == UserNetwork.gateway && Array(reply.body[0..<1]) == [18] && Array(reply.body[4...]) == [0, 1, 0, 2, 255, 255, 255, 0])
    // Time, in the version asked.
    var time = [UInt8](repeating: 0, count: 48)
    time[0] = 0x0B // version 1, client
    time.replaceSubrange(40..<48, with: [1, 2, 3, 4, 5, 6, 7, 8])
    network.transmit(udpFrame(port: 123, to: UserNetwork.gateway, port: 123, time))
    let answer = try #require(try nextPacket(network, 17, port: 123)).udpPayload
    #expect(answer.count == 48 && answer[0] == 0x0C && Array(answer[24..<32]) == [1, 2, 3, 4, 5, 6, 7, 8])
    let seconds = Double(long(answer, 40)) - 2_208_988_800
    #expect(abs(seconds - Date().timeIntervalSince1970) < 5)
}

private func query(_ name: String, type: UInt16) -> [UInt8] {
    var message: [UInt8] = [0xAB, 0xCD, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
    for label in name.split(separator: ".") { message += [UInt8(label.utf8.count)] + label.utf8 }
    return message + [0] + bytes(type) + [0, 1]
}

@Test func networkNameServerKnowsItsOwnNamesAndAsksForTheRest() throws {
    // The "Mac's name server" here is a socket of this test.
    let server = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(server) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    address.sin_port = UInt16(53).bigEndian
    // Port 53 on the loopback may be taken or refused; then only the local names are tested.
    let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    let own = query("next", type: 1)
    network.transmit(udpFrame(port: 1030, to: UserNetwork.nameServer, port: 53, own))
    var answer = try #require(try nextPacket(network, 17, port: 53)).udpPayload
    #expect(Array(answer[0..<12]) == [0xAB, 0xCD, 0x85, 0x80, 0, 1, 0, 1, 0, 0, 0, 0])
    #expect(Array(answer[12..<own.count]) == Array(own[12...]))
    #expect(Array(answer[own.count...]) == [0xC0, 12, 0, 1, 0, 1, 0, 0, 0x0E, 0x10, 0, 4] + bytes(UserNetwork.guest))
    let reverse = query("1.4.7.10.in-addr.arpa", type: 12)
    network.transmit(udpFrame(port: 1030, to: UserNetwork.nameServer, port: 53, reverse))
    answer = try #require(try nextPacket(network, 17, port: 53)).udpPayload
    #expect(Array(answer[(reverse.count + 10)...]) == [0, 5, 3] + Array("mac".utf8) + [0])
    guard bound else { return }
    // Another name goes to the Mac's server, and its answer comes back from 10.7.4.53.
    let other = query("example.com", type: 1)
    network.transmit(udpFrame(port: 1031, to: UserNetwork.nameServer, port: 53, other))
    var buffer = [UInt8](repeating: 0, count: 512)
    var from = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(server, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(server, &buffer, 512, 0, $0, &length) } }
    try #require(count == other.count && Array(buffer[0..<count]) == other)
    let response = Array(other[0..<2]) + [0x81, 0x83] + Array(other[4...])
    _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(server, response, response.count, 0, $0, length) } }
    let passed = try #require(try nextPacket(network, 17, port: 53, within: 5))
    #expect(passed.source == UserNetwork.nameServer && passed.destinationPort == 1031 && passed.udpPayload == response)
}

/// A TCP server on the Mac's loopback for the tests: `serve` gets each connection's socket.
private final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32

    init(_ serve: @escaping @Sendable (Int32) -> Void) throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && getsockname(listener, $0, &length) == 0 }
        }
        try #require(result && listen(listener, 4) == 0)
        port = UInt16(bigEndian: address.sin_port)
        let descriptor = listener
        Thread.detachNewThread {
            while case let connection = accept(descriptor, nil, nil), connection >= 0 {
                Thread.detachNewThread { serve(connection); close(connection) }
            }
        }
    }

    deinit { close(listener) }
}

/// The machine's end of one TCP connection, by hand.
private struct GuestTCP {
    let network: UserNetwork
    let port: UInt16, remote: UInt32, remotePort: UInt16
    var sequence: UInt32 = 1000
    var expected: UInt32 = 0
    var received: [UInt8] = []
    var finished = false, reset = false
    var window: UInt16 = 4096
    var segments = 0

    mutating func send(_ flags: UInt8, _ payload: [UInt8] = [], options: [UInt8] = []) {
        var segment = bytes(port) + bytes(remotePort) + bytes(sequence) + bytes(expected)
            + [UInt8(5 + options.count / 4) << 4, flags] + bytes(window) + [0, 0, 0, 0] + options + payload
        let pseudo = UserNetwork.guest >> 16 + UserNetwork.guest & 0xFFFF + remote >> 16 + remote & 0xFFFF + 6 + UInt32(segment.count)
        segment.replaceSubrange(16..<18, with: bytes(UserNetwork.checksum(segment, sum: pseudo)))
        network.transmit(ipFrame(6, to: remote, segment))
        sequence &+= UInt32(payload.count) + (flags & 0x03 != 0 ? 1 : 0)
    }

    /// Takes segments for up to `seconds` or until `done`; in-order data is kept and,
    /// with `acknowledging`, acknowledged. Returns the flags seen.
    @discardableResult
    mutating func take(within seconds: Double, acknowledging: Bool = true, until done: (GuestTCP) -> Bool) throws -> UInt8 {
        var seen: UInt8 = 0
        let deadline = Date().addingTimeInterval(seconds)
        while !done(self), Date() < deadline {
            guard let packet = try nextPacket(network, 6, port: remotePort, within: 0.02), packet.destinationPort == port else { continue }
            let body = packet.body, flags = body[13]
            seen |= flags
            segments += 1
            if flags & 0x04 != 0 { reset = true; continue }
            if flags & 0x02 != 0 { expected = long(body, 4) &+ 1; continue }
            let payload = Array(body[(Int(body[12] >> 4) * 4)...])
            guard long(body, 4) == expected else { if acknowledging { send(0x10) }; continue }
            received += payload
            expected &+= UInt32(payload.count)
            if flags & 0x01 != 0 { finished = true; expected &+= 1 }
            if acknowledging, !payload.isEmpty || flags & 0x01 != 0 { send(0x10) }
        }
        return seen
    }
}

@Test func networkCarriesATCPConnectionToTheMac() throws {
    // The server answers each chunk in capitals, and says goodbye when its peer is done.
    let server = try LoopbackServer { connection in
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = read(connection, &buffer, buffer.count), count > 0 {
            let reply = Array(String(decoding: buffer[0..<count], as: UTF8.self).uppercased().utf8)
            _ = write(connection, reply, reply.count)
        }
        _ = write(connection, Array("bye".utf8), 3)
    }
    let network = UserNetwork()
    defer { network.stop() }
    var guest = GuestTCP(network: network, port: 1025, remote: UserNetwork.gateway, remotePort: server.port)
    guest.send(0x02, options: [2, 4, 0x05, 0xB4])
    try guest.take(within: 5) { $0.expected != 0 }
    try #require(guest.expected != 0 && !guest.reset)
    guest.send(0x10)
    guest.send(0x18, Array("hello, ".utf8))
    guest.send(0x18, Array("mac".utf8))
    try guest.take(within: 5) { $0.received.count >= 10 }
    #expect(String(decoding: guest.received, as: UTF8.self) == "HELLO, MAC")
    // A segment out of order is not taken; the one in order after it is.
    guest.sequence &+= 5
    guest.send(0x18, Array("later".utf8))
    guest.sequence &-= 10
    guest.send(0x18, Array("first".utf8))
    try guest.take(within: 5) { $0.received.count >= 15 }
    #expect(String(decoding: guest.received, as: UTF8.self) == "HELLO, MACFIRST")
    // The machine closes; the Mac's side sees the end, answers and closes too.
    guest.send(0x11)
    try guest.take(within: 5) { $0.finished }
    #expect(guest.finished && String(decoding: guest.received, as: UTF8.self) == "HELLO, MACFIRSTbye")
    // The connection is gone: anything more for it is reset.
    network.settle()
    guest.send(0x10)
    guest.send(0x18, [1])
    try guest.take(within: 2) { $0.reset }
    #expect(guest.reset)
}

@Test func networkSendsWithinTheWindowAndAgainWhenUnacknowledged() throws {
    let data = (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
    let server = try LoopbackServer { connection in
        _ = data.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
    }
    let network = UserNetwork()
    defer { network.stop() }
    var guest = GuestTCP(network: network, port: 1026, remote: UserNetwork.gateway, remotePort: server.port)
    guest.window = 3000
    guest.send(0x02, options: [2, 4, 0x02, 0x00]) // segments of 512 at most
    try guest.take(within: 5) { $0.expected != 0 }
    guest.send(0x10)
    // Unacknowledged, no more than the window comes, in segments of 512.
    guest.segments = 0
    try guest.take(within: 0.3, acknowledging: false) { _ in false }
    #expect(guest.received.count == 3000 && guest.segments == 6)
    // Nothing was acknowledged, so after half a second it all comes again.
    let again = Date()
    guest.received = []
    guest.expected &-= 3000
    try guest.take(within: 3, acknowledging: false) { $0.received.count >= 3000 }
    #expect(guest.received.count == 3000 && Date().timeIntervalSince(again) > 0.15)
    // Acknowledged from here on, the rest follows, and then the end.
    guest.send(0x10)
    try guest.take(within: 10) { $0.finished }
    #expect(guest.finished && guest.received == data)
    guest.send(0x11)
}
private final class BulkService: GuestService {
    private let payload: Data
    private var send: (@Sendable (Data) -> Void)?
    init(_ payload: Data) { self.payload = payload }
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        self.send = send
        send(payload)
    }
    func received(_ data: Data) { send?(payload) }
    func drained() {}
    func closed() { send = nil }
}

@Test func networkTCPRetainsUnacknowledgedBytesAcrossRefills() throws {
    let payload = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    let network = UserNetwork()
    defer { network.stop() }
    network.addService(port: 7001) { BulkService(payload) }
    var guest = GuestTCP(network: network, port: 1041, remote: UserNetwork.gateway, remotePort: 7001)
    guest.send(0x02, options: [2, 4, 0x02, 0x00])
    try guest.take(within: 5) { $0.expected != 0 }
    guest.send(0x10)
    try guest.take(within: 5, acknowledging: false) { $0.received.count >= 4096 }
    try #require(guest.received == Array(payload.prefix(4096)))
    // Acknowledge only part of the window, then request more while old bytes remain.
    guest.expected &-= 2048
    guest.received.removeLast(2048)
    guest.window = 0
    guest.send(0x18, [1])
    network.settle()
    // Reopen the window after the remaining bytes must be retransmitted.
    guest.window = 4096
    guest.send(0x10)
    try guest.take(within: 10) { $0.received.count == payload.count * 2 }
    #expect(guest.received == Array(payload) + Array(payload))
    // A fully drained buffer must also accept another response.
    guest.send(0x18, [2])
    try guest.take(within: 10) { $0.received.count == payload.count * 3 }
    #expect(guest.received == Array(payload) + Array(payload) + Array(payload))
}

@Test func networkTCPFastRetransmitsAfterPartialAcknowledgement() throws {
    let payload = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    network.addService(port: 7003) { BulkService(payload) }
    var guest = GuestTCP(network: network, port: 1043, remote: UserNetwork.gateway, remotePort: 7003)
    guest.window = 65_535
    guest.send(0x02, options: [2, 4, 0x05, 0xB4])
    try guest.take(within: 5) { $0.expected != 0 }
    let first = guest.expected
    guest.send(0x10)
    try guest.take(within: 5, acknowledging: false) { $0.received.count >= 65_535 }
    try #require(guest.received == Array(payload.prefix(65_535)))
    guest.send(0x10)
    try guest.take(within: 5, acknowledging: false) { $0.received.count >= 131_070 }
    try #require(guest.received == Array(payload.prefix(131_070)))
    // Leave an unacknowledged suffix after consuming more than half of the buffer.
    guest.received.removeLast(31_070)
    guest.expected = first &+ 100_000
    guest.window = 0
    guest.send(0x10)
    network.settle()
    guest.window = 4096
    guest.send(0x10)
    for _ in 0..<3 { guest.send(0x10) }
    let replay = try #require(try nextPacket(network, 6, port: 7003, within: 0.4))
    #expect(long(replay.body, 4) == guest.expected)
    let header = Int(replay.body[12] >> 4) * 4
    let bytes = Array(replay.body[header...])
    try #require(bytes == Array(payload[100_000..<100_000 + bytes.count]))
    guest.received += bytes
    guest.expected &+= UInt32(bytes.count)
    guest.send(0x10)
    try guest.take(within: 10) { $0.received.count == payload.count }
    #expect(guest.received == Array(payload))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_TCP_BENCHMARK"] == "1"))
func networkTCPBufferBenchmark() throws {
    for size in [65_536, 1_000_000, 4_000_000] {
        let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
        var samples: [Double] = []
        for sample in 0..<8 {
            let network = UserNetwork(nameServer: "127.0.0.1")
            defer { network.stop() }
            network.addService(port: 7002) { BulkService(payload) }
            var guest = GuestTCP(network: network, port: 1042, remote: UserNetwork.gateway, remotePort: 7002)
            guest.window = 65_535
            guest.send(0x02, options: [2, 4, 0x05, 0xB4])
            try guest.take(within: 5) { $0.expected != 0 }
            try #require(guest.expected != 0 && !guest.reset)
            let start = ProcessInfo.processInfo.systemUptime
            guest.send(0x10)
            try guest.take(within: 20) { $0.received.count == payload.count }
            network.settle()
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            try #require(guest.received == Array(payload) && !guest.reset)
            if sample > 0 { samples.append(elapsed) }
        }
        print("TCP BUFFER bytes=\(size) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}



@Test func networkGatewayServesNetInfo() throws {
    let network = UserNetwork()
    defer { network.stop() }
    // The broadcast that asks for the parent domain, as NeXTSTEP 3.3 sends it, is answered
    // from the gateway.
    let bind = rpcCall(program: 100_000, version: 2, procedure: 5,
                       bytes(UInt32(200_100_001)) + bytes(UInt32(1)) + bytes(UInt32(8)) + bytes(UInt32(32)) + bytes(UserNetwork.guest)
                       + bytes(UInt32(5)) + Array("local".utf8) + [0, 0, 0] + bytes(UInt32(7)) + Array("network".utf8) + [0, 0, 0, 0, 0])
    network.transmit(udpFrame(port: 2561, to: UserNetwork.broadcast, port: 111, bind))
    let found = try #require(try nextPacket(network, 17, port: 111))
    #expect(found.source == UserNetwork.gateway && found.destinationPort == 2561)
    // The port of the binding program, and its answer, which is nothing: "answers only if the
    // given binding is served".
    #expect(Array(found.udpPayload.suffix(12)) == bytes(UInt32(0)) + bytes(UInt32(986)) + bytes(UInt32(0)))
    // The domain itself is read over TCP, on the port the binding program names.
    network.transmit(udpFrame(port: 705, to: UserNetwork.gateway, port: 986, rpcCall(program: 200_100_001, procedure: 3, bytes(UInt32(7)) + Array("network".utf8) + [0])))
    let registered = try #require(try nextPacket(network, 17, port: 986)).udpPayload
    #expect(Array(registered.suffix(8)) == bytes(UInt32(987)) + bytes(UInt32(987)))
    var guest = GuestTCP(network: network, port: 711, remote: UserNetwork.gateway, remotePort: 987)
    guest.send(0x02)
    try guest.take(within: 5) { $0.expected != 0 }
    guest.send(0x10)
    let root = rpcCall(program: 200_100_000, version: 2, procedure: 2)
    guest.send(0x18, bytes(UInt32(0x8000_0000) | UInt32(root.count)) + root)
    try guest.take(within: 5) { $0.received.count >= 40 }
    #expect(guest.received == bytes(UInt32(0x8000_0000 | 36)) + bytes(UInt32(0x1234_5678)) + bytes(UInt32(1)) + [UInt8](repeating: 0, count: 20) + bytes(UInt32(0)) + bytes(UInt32(0)))
    // The machine closes, and so does the server.
    guest.send(0x11)
    try guest.take(within: 5) { $0.finished }
    #expect(guest.finished && !guest.reset)
}

/// A service that greets, answers in capitals, and says when the machine has it all.
private final class ShoutingService: GuestService, @unchecked Sendable {
    nonisolated(unsafe) static var log: [String] = []
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        self.send = send
        self.close = close
        send(Data("hello\n".utf8))
    }
    func received(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        Self.log.append("received \(text)")
        if text == "bye" { send?(Data("BYE".utf8)); close?() } else { send?(Data(text.uppercased().utf8)) }
    }
    func drained() { Self.log.append("drained") }
    func closed() { Self.log.append("closed") }
}

@Test func networkGivesGatewayPortsToServicesOfThisProgram() throws {
    let network = UserNetwork()
    defer { network.stop() }
    ShoutingService.log = []
    network.addService(port: 7000) { ShoutingService() }
    var guest = GuestTCP(network: network, port: 1040, remote: UserNetwork.gateway, remotePort: 7000)
    guest.send(0x02)
    try guest.take(within: 5) { $0.expected != 0 }
    guest.send(0x10)
    try guest.take(within: 5) { $0.received.count >= 6 }
    guest.send(0x18, Array("abc".utf8))
    try guest.take(within: 5) { $0.received.count >= 9 }
    #expect(String(decoding: guest.received, as: UTF8.self) == "hello\nABC")
    // The service ends the connection after its last words.
    guest.send(0x18, Array("bye".utf8))
    try guest.take(within: 5) { $0.finished }
    #expect(guest.finished && String(decoding: guest.received, as: UTF8.self) == "hello\nABCBYE")
    guest.send(0x11)
    network.settle()
    network.settle()
    #expect(ShoutingService.log == ["drained", "received abc", "drained", "received bye", "closed"])
}

@Test func networkRefusesWhatTheMacRefuses() throws {
    // A port with nothing listening: one that was bound a moment ago and is closed again.
    let closed = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(closed, $0, length); return getsockname(closed, $0, &length) } }
    close(closed)
    let network = UserNetwork()
    defer { network.stop() }
    var guest = GuestTCP(network: network, port: 1027, remote: UserNetwork.gateway, remotePort: UInt16(bigEndian: address.sin_port))
    guest.send(0x02)
    try guest.take(within: 10) { $0.reset }
    #expect(guest.reset && guest.expected == 0)
    // An address of the private network that is no one's: reset at once.
    var nobody = GuestTCP(network: network, port: 1028, remote: UserNetwork.network | 77, remotePort: 80)
    nobody.send(0x02)
    try nobody.take(within: 2) { $0.reset }
    #expect(nobody.reset)
}

@Test func networkCarriesUDPBothWays() throws {
    let server = socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(server) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ready = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, length) == 0 && getsockname(server, $0, &length) == 0 } }
    try #require(ready)
    let port = UInt16(bigEndian: address.sin_port)
    let network = UserNetwork()
    defer { network.stop() }
    network.transmit(udpFrame(port: 2000, to: UserNetwork.gateway, port: port, Array("ping".utf8)))
    var buffer = [UInt8](repeating: 0, count: 3000)
    var from = sockaddr_in()
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(server, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(server, &buffer, buffer.count, 0, $0, &length) } }
    try #require(count == 4 && Array(buffer[0..<4]) == Array("ping".utf8))
    // The answer is longer than a frame holds: it arrives as two fragments.
    let answer = (0..<2000).map { UInt8(truncatingIfNeeded: $0) }
    _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(server, answer, answer.count, 0, $0, length) } }
    var fragments: [[UInt8]] = []
    let deadline = Date().addingTimeInterval(5)
    while fragments.count < 2, Date() < deadline {
        guard let frame = next(network, within: 0.05), word(frame, 12) == 0x0800, frame[23] == 17, long(frame, 26) == UserNetwork.gateway,
              word(frame, 20) & 0x3FFF != 0 else { continue }
        fragments.append(frame)
    }
    try #require(fragments.count == 2)
    #expect(word(fragments[0], 20) == 0x2000 && word(fragments[1], 20) == 185 && word(fragments[0], 18) == word(fragments[1], 18))
    let body = Array(fragments[0][34..<14 + Int(word(fragments[0], 16))]) + Array(fragments[1][34..<14 + Int(word(fragments[1], 16))])
    #expect(word(body, 0) == port && word(body, 2) == 2000 && Array(body[8...]) == answer)
}

/// A network that keeps what is sent to it and hands out what it is given.
private final class RecordingNetwork: NetworkAttachment, @unchecked Sendable {
    var sent: [[UInt8]] = []
    var waiting: [[UInt8]] = []
    func transmit(_ frame: [UInt8]) { sent.append(frame) }
    func receive() -> [UInt8]? { waiting.isEmpty ? nil : waiting.removeFirst() }
}

private func ethernetROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test(arguments: [false, true], [10, 2500]) func ethernetExchangesFramesWithItsNetwork(turbo: Bool, speed: Int) throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040, turbo: turbo)
    bus.networkSpeed = speed
    let network = RecordingNetwork()
    // Bit $20 of BMAP byte $34 reads 1 while nothing is attached to the network connector.
    if !turbo { #expect(try bus.readByte(at: 0x020C_0034) & 0x20 == 0x20) }
    bus.network = network
    if !turbo { #expect(try bus.readByte(at: 0x020C_0034) & 0x20 == 0) }
    let outgoing: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + guestMAC + (0..<50).map { UInt8($0) }
    for (index, byte) in outgoing.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
    for (index, byte) in guestMAC.enumerated() { try bus.writeByte(byte, at: 0x0200_6008 + UInt32(index)) }
    if turbo {
        try bus.writeByte(0x84, at: 0x0200_6004)             // transmitter on, twisted pair
        try bus.writeByte(0x82, at: 0x0200_6005)             // receiver on, own address and broadcast
        #expect(try bus.readByte(at: 0x0200_6006) & 0x40 == 0) // the twisted pair is good
    } else {
        try bus.writeByte(0x90, at: 0x020C_0034)             // the board's twisted-pair transceiver
        try bus.writeByte(0x02, at: 0x0200_6004)             // no loopback
        try bus.writeByte(0x01, at: 0x0200_6005)             // own address and broadcast
    }
    try bus.writeLong(0x0400_2000, at: 0x0200_4150)          // RX next
    try bus.writeLong(0x0400_2800, at: 0x0200_4154)          // RX limit
    try bus.writeLong(0x0001_0000, at: 0x0200_0150)          // RX enable
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)          // TX next
    try bus.writeLong(0x8400_1000 + UInt32(outgoing.count + (turbo ? 0 : 15)), at: 0x0200_4114) // TX limit + EOP
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)          // TX enable
    try bus.writeByte(0x00, at: 0x0200_6006)                 // leave reset
    // A frame for another machine is passed over, the one for this machine taken.
    var incoming = guestMAC + UserNetwork.gatewayMAC + (0..<80).map { UInt8(200 - $0) }
    network.waiting = [[2, 2, 2, 2, 2, 2] + incoming[6...], incoming]
    for _ in 0..<40_000 { try bus.tick() }
    #expect(network.sent == [outgoing])
    #expect(try bus.readByte(at: 0x0200_6000) & 0x22 == 0)                  // no collision, nothing heard back
    #expect(network.waiting.isEmpty)
    #expect(try bus.readByte(at: 0x0200_6002) & 0x80 != 0)                  // packet OK
    #expect(try bus.longRead(at: 0x0200_0150) & 0x0800_0000 != 0)           // RX complete
    incoming += [0x4E, 0x8F, 0xD0, 0x31]                                    // Python zlib.crc32 fixture, little-endian
    for (index, byte) in incoming.enumerated() { #expect(try bus.readByte(at: 0x0400_2000 + UInt32(index)) == byte) }
    #expect(bus.ram[0x2000 + incoming.count] == 0)
    // Unplugged again, a transmission goes to nobody, and the chip reports nothing.
    bus.network = nil
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)
    try bus.writeLong(0x8400_1040, at: 0x0200_4114)
    try bus.writeLong(0x0009_0000, at: 0x0200_0110)
    for _ in 0..<bus.instructions(forMicroseconds: 2500) { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6000) & 0x02 == 0)
    #expect(try bus.longRead(at: 0x0200_0110) & 0x0900_0000 == 0x0800_0000) // TX complete, disabled
    #expect(network.sent.count == 1)
}



/// The next frame comes when the driver has answered for the one before it, and no sooner: until
/// then it waits on the wire (MacXT2's rule).
@Test(arguments: [10, 100, 2500])
func ethernetBringsTheNextFrameWhenTheDriverHasAnsweredForTheLast(speed: Int) throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040, turbo: true)
    let network = RecordingNetwork()
    bus.network = network
    bus.networkSpeed = speed
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        for _ in 0..<bus.instructions(forMicroseconds: microseconds) { try bus.tick() }
    }
    func holds(_ bus: inout NeXTBus, _ frame: [UInt8], at address: UInt32) throws -> Bool {
        try frame.enumerated().allSatisfy { try bus.readByte(at: address + UInt32($0.offset)) == $0.element }
    }
    for (index, byte) in guestMAC.enumerated() { try bus.writeByte(byte, at: 0x0200_6008 + UInt32(index)) }
    try bus.writeByte(0x84, at: 0x0200_6004)                 // transmitter on, twisted pair
    try bus.writeByte(0x82, at: 0x0200_6005)                 // receiver on, own address and broadcast
    try bus.writeByte(0x00, at: 0x0200_6006)                 // leave reset
    // A buffer and the one after it, as NeXTSTEP's driver gives them to the channel.
    try bus.writeLong(0x0400_2000, at: 0x0200_4150)          // RX next
    try bus.writeLong(0x0400_2800, at: 0x0200_4154)          // RX limit
    try bus.writeLong(0x0400_3000, at: 0x0200_4158)          // RX start
    try bus.writeLong(0x0400_3800, at: 0x0200_415C)          // RX stop
    try bus.writeLong(0x0003_0000, at: 0x0200_0150)          // RX enable, with the buffer after
    let frames = (1...3).map { guestMAC + UserNetwork.gatewayMAC + [UInt8](repeating: UInt8($0), count: 80) }
    network.waiting = frames
    // The wire was silent: the first frame is in at once.
    try advance(&bus, microseconds: 10)
    #expect(try holds(&bus, frames[0], at: 0x0400_2000))
    // The channel has gone on to its second buffer, and its interrupt for the first stands:
    // the next frame waits, however long.
    try advance(&bus, microseconds: 5000)
    #expect(try !holds(&bus, frames[1], at: 0x0400_3000))
    #expect(try bus.longRead(at: 0x0200_4050) == 0x0400_2000 + UInt32(frames[0].count + 4))
    // The driver answers, with another buffer, and has the frame the moment it has done so.
    try bus.writeLong(0x0400_4000, at: 0x0200_4158)
    try bus.writeLong(0x0400_4800, at: 0x0200_415C)
    try bus.writeLong(0x000E_0000, at: 0x0200_0150)          // clear complete, with the buffer after
    try advance(&bus, microseconds: 2)
    #expect(try holds(&bus, frames[1], at: 0x0400_3000))
    try advance(&bus, microseconds: 5000)
    #expect(try !holds(&bus, frames[2], at: 0x0400_4000))
    try bus.writeLong(0x000C_0000, at: 0x0200_0150)          // clear complete
    try advance(&bus, microseconds: 2)
    #expect(network.waiting.isEmpty)
    #expect(try holds(&bus, frames[2], at: 0x0400_4000))
    #expect(try bus.readByte(at: 0x0200_6002) & 0x01 == 0)                  // no overflow
}
