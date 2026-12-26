import Foundation
import Network
import Testing
@testable import UserModeNetwork

// A program on the Mac (a socket) at one end, the guest's TCP, played by the test, at the other.

private let guestMAC: [UInt8] = [2, 0, 0, 0, 0, 1]

private struct Segment {
    var from: UInt16, to: UInt16, sequence: UInt32, acknowledgement: UInt32, flags: UInt8, payload: [UInt8], segmentSize: UInt16?
}

private func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
private func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 255)] }

/// The guest: one port that is called, and what it says.
private final class Guest {
    let network = UserNetwork(nameServer: "127.0.0.1")
    deinit { network.stop() }

    /// The next TCP segment to the guest, checksums checked.
    func next(within seconds: Double = 2) -> Segment? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            while let frame = network.receive() {
                guard frame[12] == 8, frame[13] == 0, frame[23] == 6 else { continue }
                let ip = Array(frame[14...]), total = Int(ip[2]) << 8 | Int(ip[3]), tcp = Fields(Array(ip[20..<total]))
                #expect(ip[12..<20] == (bytes(UserNetwork.gateway) + bytes(UserNetwork.guest))[...])
                #expect(UserNetwork.checksum(tcp[0..<tcp.count], sum: Checksum.pseudoHeader(UserNetwork.gateway, UserNetwork.guest, 6, tcp.count)) == 0)
                let header = Int(tcp.byte(12) >> 4) * 4
                return Segment(from: tcp.word(0), to: tcp.word(2), sequence: tcp.long(4), acknowledgement: tcp.long(8), flags: tcp.byte(13),
                               payload: Array(tcp.from(header)), segmentSize: header >= 24 && tcp.word(20) == 0x0204 ? tcp.word(22) : nil)
            }
            usleep(500)
        } while Date() < end
        return nil
    }

    func say(to: UInt16, from: UInt16, _ sequence: UInt32, _ acknowledgement: UInt32, _ flags: UInt8, _ payload: [UInt8] = [], options: [UInt8] = []) {
        var tcp = bytes(from) + bytes(to) + bytes(sequence) + bytes(acknowledgement) + [UInt8(20 + options.count) << 2, flags]
        tcp += bytes(UInt16(8192)) + [0, 0, 0, 0] + options + payload
        tcp.replaceSubrange(16..<18, with: bytes(UserNetwork.checksum(tcp, sum: Checksum.pseudoHeader(UserNetwork.guest, UserNetwork.gateway, 6, tcp.count))))
        var ip: [UInt8] = [0x45, 0] + bytes(UInt16(20 + tcp.count)) + [0, 1, 0, 0, 64, 6, 0, 0] + bytes(UserNetwork.guest) + bytes(UserNetwork.gateway)
        ip.replaceSubrange(10..<12, with: bytes(UserNetwork.checksum(ip)))
        network.transmit(UserNetwork.gatewayMAC + guestMAC + [8, 0] + ip + tcp)
    }

    /// Answers a call: the guest is at 5001 after it. Returns the call.
    func answer(_ port: UInt16) throws -> Segment {
        let call = try #require(next())
        #expect(call.flags == 0x02 && call.acknowledgement == 0 && call.to == port && call.segmentSize == 1460 && call.payload.isEmpty)
        say(to: call.from, from: port, 5000, call.sequence &+ 1, 0x12, options: [2, 4, 5, 0xB4])
        let done = try #require(next())
        #expect(done.flags == 0x10 && done.sequence == call.sequence &+ 1 && done.acknowledgement == 5001)
        return call
    }
}

/// A socket of the Mac's.
private final class Client {
    let number = socket(AF_INET, SOCK_STREAM, 0)
    init?(_ port: UInt16) {
        var address = sockaddr_in(), wait = timeval(tv_sec: 3, tv_usec: 0)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        setsockopt(number, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(number, $0, 16) } }
        guard ok == 0 else { return nil }
    }
    deinit { close(number) }
    func write(_ text: String) { _ = Array(text.utf8).withUnsafeBytes { send(number, $0.baseAddress, $0.count, 0) } }
    /// What comes, until `count` bytes are there; less at the end of the stream; nil when nothing comes.
    func read(_ count: Int) -> String? {
        var all: [UInt8] = [], piece = [UInt8](repeating: 0, count: count)
        while all.count < count {
            let got = recv(number, &piece, count - all.count, 0)
            if got < 0 { return all.isEmpty ? nil : String(decoding: all, as: UTF8.self) }
            if got == 0 { break }
            all += piece[..<got]
        }
        return String(decoding: all, as: UTF8.self)
    }
}

/// Forwards a port of the Mac's that nobody has.
private func forward(_ guest: Guest, _ port: UInt16) throws -> UInt16 {
    for _ in 0..<50 {
        let own = UInt16.random(in: 20_000...40_000)
        if (try? guest.network.forward(#require(ForwardedPort("\(own):\(port)")))) != nil { return own }
    }
    throw CancellationError()
}

@Test func forwardedPortsAreWrittenAsPairs() throws {
    let telnet = try #require(ForwardedPort("8023:23"))
    #expect(telnet.mac == 8023 && telnet.guest == 23 && telnet.description == "8023:23")
    for text in ["", "23", "8023:", ":23", "0:23", "8023:0", "70000:23", "1:2:3", "a:b", "-1:2", "8023: 23"] { #expect(ForwardedPort(text) == nil) }
    #expect(ForwardedPort.list("8023:23, 8021:21\t80:80")?.map(\.guest) == [23, 21, 80])
    #expect(ForwardedPort.list(" ") == [])
    #expect(ForwardedPort.list("8023:23,8023:21") == nil && ForwardedPort.list("8023:23,x") == nil)
}

@Test func aProgramOnTheMacReachesTheGuest() throws {
    let guest = Guest(), port = try forward(guest, 23)
    let client = try #require(Client(port))
    client.write("early")                   // before the guest has answered
    let call = try guest.answer(23)
    let hello = try #require(guest.next())
    #expect(hello.payload == Array("early".utf8) && hello.sequence == call.sequence &+ 1)
    let mine = hello.sequence &+ 5
    guest.say(to: call.from, from: 23, 5001, mine, 0x18, Array("login: ".utf8))
    #expect(try #require(guest.next()).acknowledgement == 5008)
    #expect(client.read(7) == "login: ")
    // The guest hangs up; the client sees the end, and hangs up too.
    guest.say(to: call.from, from: 23, 5008, mine, 0x11)
    #expect(try #require(guest.next()).acknowledgement == 5009)
    #expect(client.read(1) == "")
    shutdown(client.number, SHUT_WR)
    let last = try #require(guest.next())
    #expect(last.flags & 1 == 1 && last.sequence == mine)
    guest.say(to: call.from, from: 23, 5009, mine &+ 1, 0x10)
    guest.network.settle()
    // A second client gets a connection of its own.
    let second = try #require(Client(port))
    #expect(try guest.answer(23).from != call.from)
    _ = second
}

@Test func aGuestThatDoesNotListenOrDoesNotHear() throws {
    let guest = Guest(), port = try forward(guest, 79)
    // Refused.
    let client = try #require(Client(port)), call = try #require(guest.next())
    guest.say(to: call.from, from: 79, 0, call.sequence &+ 1, 0x14)
    #expect([nil, ""].contains(client.read(1)))
    // Called again until it answers, with the same number; its answer repeated is acknowledged again.
    let other = try #require(Client(port))
    _ = other
    let first = try #require(guest.next()), again = try #require(guest.next())
    #expect(again.sequence == first.sequence && again.flags == 2 && again.from == first.from)
    for _ in 0..<2 {
        guest.say(to: first.from, from: 79, 5000, first.sequence &+ 1, 0x12)
        #expect(try #require(guest.next()).acknowledgement == 5001)
    }
}

@Test func portsAreGivenBackAndNotTakenTwice() throws {
    let guest = Guest(), port = try forward(guest, 23), other = Guest()
    #expect(throws: ForwardedPort.Unavailable.self) { try other.network.forward(#require(ForwardedPort("\(port):23"))) }
    guest.network.stop()
    #expect(Client(port) == nil)
    try other.network.forward(#require(ForwardedPort("\(port):23")))
    #expect(throws: ForwardedPort.Unavailable.self) { try guest.network.forward(#require(ForwardedPort("\(port + 1):23"))) }
}

@Test func twoPrivateNetworksKeepBootRepliesSeparate() throws {
    let first = Guest(), second = Guest()
    #expect(first.network !== second.network)
    #expect(first.network.engine !== second.network.engine)
    func request(_ guest: Guest, transaction: UInt32) throws {
        var boot = [UInt8](repeating: 0, count: 240)
        boot.replaceSubrange(0..<3, with: [1, 1, 6])
        boot.replaceSubrange(4..<8, with: bytes(transaction))
        boot.replaceSubrange(28..<34, with: guestMAC)
        boot.replaceSubrange(236..<240, with: [99, 130, 83, 99])
        let udp = bytes(UInt16(68)) + bytes(UInt16(67)) + bytes(UInt16(248)) + [0, 0] + boot
        var ip: [UInt8] = [0x45, 0] + bytes(UInt16(268)) + [0, 1, 0, 0, 64, 17, 0, 0]
        ip += bytes(UInt32(0)) + bytes(UInt32.max)
        ip.replaceSubrange(10..<12, with: bytes(UserNetwork.checksum(ip)))
        guest.network.transmit([UInt8](repeating: 255, count: 6) + guestMAC + [8, 0] + ip + udp)
        guest.network.settle()
        var replies: [[UInt8]] = []
        while let frame = guest.network.receive() {
            if frame.count >= 282, frame[23] == 17, Fields(frame).word(34) == 67 { replies.append(frame) }
        }
        #expect(replies.count == 1)
        let reply = Fields(try #require(replies.first))
        #expect(reply.byte(42) == 2)
        #expect(reply.long(46) == transaction)
        #expect(reply.long(58) == UserNetwork.guest)
        #expect(reply.long(62) == UserNetwork.gateway)
    }
    try request(first, transaction: 1)
    #expect(second.network.receive() == nil)
    try request(second, transaction: 1)
    while first.network.receive() != nil {}
    try request(second, transaction: 2)
    #expect(first.network.receive() == nil)
    first.network.stop()
    try request(second, transaction: 3)
}

@Test func twoPrivateNetworksKeepForwardedStreamsSeparate() throws {
    let first = Guest(), second = Guest()
    let firstPort = try forward(first, 23), secondPort = try forward(second, 23)
    #expect(firstPort != secondPort)
    let firstClient = try #require(Client(firstPort)), secondClient = try #require(Client(secondPort))
    firstClient.write("first")
    secondClient.write("other")
    let firstCall = try first.answer(23), secondCall = try second.answer(23)
    let firstData = try #require(first.next()), secondData = try #require(second.next())
    #expect(firstData.payload == Array("first".utf8))
    #expect(secondData.payload == Array("other".utf8))
    first.say(to: firstCall.from, from: 23, 5001, firstData.sequence &+ 5, 0x18, Array("one".utf8))
    second.say(to: secondCall.from, from: 23, 5001, secondData.sequence &+ 5, 0x18, Array("two".utf8))
    #expect(firstClient.read(3) == "one")
    #expect(secondClient.read(3) == "two")
    first.network.stop()
    second.say(to: secondCall.from, from: 23, 5004, secondData.sequence &+ 5, 0x18, Array("alive".utf8))
    #expect(secondClient.read(5) == "alive")
}

@Test func filesGetAPortOfTheirOwn() throws {
    let guest = Guest(), port = try forward(guest, 21)
    let client = try #require(Client(port)), call = try guest.answer(21), mine = call.sequence &+ 1
    var said: UInt32 = 5001
    func server(_ text: String) throws {
        guest.say(to: call.from, from: 21, said, mine, 0x18, Array(text.utf8))
        said &+= UInt32(text.utf8.count)
        #expect(try #require(guest.next()).acknowledgement == said)
    }
    // Everything else passes as it is, also what only begins like the answer.
    try server("220 next FTP server\r\n22")
    try server("6 Transfer complete.\r\n227 none\r\n227 At (10,7,4,21,4,1)\r\n")
    let plain = "220 next FTP server\r\n226 Transfer complete.\r\n227 none\r\n227 At (10,7,4,21,4,1)\r\n"
    #expect(client.read(plain.utf8.count) == plain)
    // The answer in pieces, with more behind it.
    try server("200 ok\r\n227 Entering Passive Mode (10,7,")
    try server("4,20,4,1)\r\n150 ")
    #expect(client.read(8) == "200 ok\r\n")
    var line = ""
    while line.utf8.last != 10 { line += try #require(client.read(1)) }
    let numbers = line.split { !$0.isNumber }.compactMap { Int($0) }
    #expect(line.hasPrefix("227 ") && numbers.count == 7 && Array(numbers[1..<5]) == [127, 0, 0, 1])
    #expect(client.read(4) == "150 ")
    // That port leads to the one the guest named, once.
    let own = UInt16(numbers[5] << 8 | numbers[6]), transfer = try #require(Client(own))
    let data = try guest.answer(1025)
    guest.say(to: data.from, from: 1025, 5001, data.sequence &+ 1, 0x19, Array("file".utf8))
    #expect(transfer.read(10) == "file")
    #expect(Client(own) == nil)
}

/// A session the Mac's side ended leaves its port waiting in the system for a while. The NeXT
/// started again must get it all the same.
@Test func aPortCanBeHadAgainRightAfterASession() throws {
    let guest = Guest(), port = try forward(guest, 23)
    do {
        let client = try #require(Client(port)), call = try guest.answer(23), mine = call.sequence &+ 1
        guest.say(to: call.from, from: 23, 5001, mine, 0x11)            // the guest hangs up first
        _ = guest.next()
        #expect(client.read(1) == "")
        shutdown(client.number, SHUT_WR)
        _ = guest.next()
        guest.say(to: call.from, from: 23, 5002, mine &+ 1, 0x10)
        guest.network.settle()
    }
    guest.network.stop()
    let next = Guest()
    try next.network.forward(#require(ForwardedPort("\(port):23")))
    #expect(Client(port) != nil)
}

@Test func aPortIsFreeWhenStopReturns() throws {
    var port: UInt16?
    for _ in 0..<100 {
        let network = UserNetwork(nameServer: "127.0.0.1")
        if let port {
            try network.forward(#require(ForwardedPort("\(port):23")))
        } else {
            port = (20_000...40_000).first { (try? network.forward(#require(ForwardedPort("\($0):23")))) != nil }
        }
        network.stop()
    }
}
