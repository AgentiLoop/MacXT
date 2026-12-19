// The guest's private network: its public interface, the frame queues, frames to and from
// the guest (Ethernet, ARP, IP dispatch) and the timer. From CLEANROOM_II.md, sections 3,
// 4.1–4.3 and 4.11.
// Manual: RFC 826 (ARP). The addresses, what the gateway answers and the timer are MacXT's
//   own ([compat]).
import MB8795Ethernet
import Foundation
import Network

/// A private 10.7.4.0/24 network behind a NAT that is this Mac, needing no privileges.
///
/// The gateway (10.7.4.1) answers ARP, ping, BOOTP/DHCP, RIP, NTP, NetInfo and the names
/// "next" and "mac" itself; the guest's other TCP connections and UDP datagrams leave through
/// ordinary host sockets. Frames are handled on a serial queue.
public final class UserNetwork: NetworkAttachment, @unchecked Sendable {
    // The network's fixed plan.
    static let network: UInt32 = 0x0A07_0400, mask: UInt32 = 0xFFFF_FF00
    static let gateway = network | 1, nameServer = network | 53, guest = network | 20, broadcast = network | 0xFF
    static let gatewayMAC: [UInt8] = [0x02, 0x4D, 0x58, 0x54, 0x00, 0x01]
    static let guestName = "next", gatewayName = "mac"

    struct FlowKey: Hashable {
        let guestPort: UInt16
        let address: UInt32
        let port: UInt16
    }

    let queue = DispatchQueue(label: "MacXT network")

    // Shared with any thread, under `lock`.
    let lock = NSLock()
    /// Frames for the guest from `toGuestHead` on: taking one advances the head instead of
    /// shifting every queued frame down (`removeFirst`).
    var toGuest: [[UInt8]] = []
    var toGuestHead = 0
    var sentCount = 0, receivedCount = 0

    // Owned by `queue`.
    var guestAddress = UserNetwork.guest
    var services: [UInt16: @Sendable () -> any GuestService] = [:]
    var guestMAC: [UInt8] = Array(repeating: 0xFF, count: 6)
    var identification: UInt16 = 1
    lazy var tcp = UserTCP(network: self)
    var datagrams: [FlowKey: Datagrams] = [:]
    let netInfo = NetInfoServer(machine: UserNetwork.guestName, address: UserNetwork.guest,
                                        gatewayName: UserNetwork.gatewayName, gateway: UserNetwork.gateway,
                                        nameServer: UserNetwork.nameServer)
    var timer: DispatchSourceTimer?
    var routeDue = DispatchTime.now()
    var pings: DispatchSourceRead?
    var stopped = false

    let gatewayHost: String
    let hostNameServer: String

    /// A UDP conversation the guest started with something outside.
    final class Datagrams: @unchecked Sendable {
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

    // MARK: Frames to the guest

    func emitFrame<Bytes: Collection>(_ type: UInt16, to mac: [UInt8]? = nil,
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

    func emitUDP(from source: (UInt32, UInt16), to destination: (UInt32, UInt16), _ payload: [UInt8]) {
        var datagram = Self.bytes(source.1) + Self.bytes(destination.1) + Self.bytes(UInt16(8 + payload.count)) + [0, 0] + payload
        let sum = Self.checksum(datagram, sum: Self.pseudoSum(source.0, destination.0, 17, datagram.count))
        Self.put(sum == 0 ? 0xFFFF : sum, into: &datagram, at: 6)
        emitIP(17, from: source.0, to: destination.0, datagram)
    }

    // MARK: Frames from the guest

    func frameFromGuest(_ frame: [UInt8]) {
        guard !stopped, frame.count >= 14 else { return }
        if frame[6] & 1 == 0 { guestMAC = Array(frame[6..<12]) }
        if timer == nil { startTimer() }
        switch Self.word(frame[...], 12) {
        case 0x0806: arp(frame.dropFirst(14))
        case 0x0800: ip(frame.dropFirst(14))
        default: break
        }
    }

    func arp(_ packet: ArraySlice<UInt8>) {
        guard packet.count >= 28, Self.word(packet, 0) == 1, Self.word(packet, 2) == 0x0800, Self.word(packet, 6) == 1 else { return }
        let sender = Self.long(packet, 14), target = Self.long(packet, 24)
        guard target != sender, target != 0, !(target == guestAddress && sender != 0) else { return }
        let requester = Array(packet.dropFirst(8).prefix(6))
        // Everyone else on the wire is the gateway.
        emitFrame(0x0806, to: requester, [0, 1, 8, 0, 6, 4, 0, 2] + Self.gatewayMAC + Self.bytes(target) + requester + Self.bytes(sender))
    }

    func ip(_ packet: ArraySlice<UInt8>) {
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

    // MARK: Time

    func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func tick() {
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
