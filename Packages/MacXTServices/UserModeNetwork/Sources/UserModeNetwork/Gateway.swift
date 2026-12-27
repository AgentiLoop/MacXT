// The other end of the guest's wire: what frames it answers and how, and what it does in time.
// From CLEANROOM_II.md, sections 4.2, 4.3 and 4.11.
// Manual: RFC 826 (ARP), RFC 791 (IP). What the gateway answers and when is MacXT's own
//   ([compat]).
import Foundation
import Network

/// Everything on the private network that is not the guest. All of it runs on `queue`.
///
/// It has to be stopped to be freed: a running network waits on sockets and a timer.
final class Gateway: @unchecked Sendable {
    /// A conversation of the guest's with something else, TCP or UDP.
    struct FlowKey: Hashable {
        let guestPort: UInt16
        let address: UInt32
        let port: UInt16
    }

    let queue: DispatchQueue
    let gatewayHost: String
    private let nameServerOverride: String?
    private let systemNameServer: @Sendable () -> String?
    var hostNameServer: String? { nameServerOverride ?? systemNameServer() }
    private let line: FrameLine

    var services: [UInt16: @Sendable () -> any GuestService] = [:]
    private(set) var netInfo: NetInfoServer
    let programs = RemotePrograms()
    private var printer: NetworkPrinter?, folder: String?

    // The guest, as its frames show it.
    private(set) var guestAddress = UserNetwork.guest
    private var guestMAC: [UInt8] = Array(repeating: 0xFF, count: 6)
    private var identification: UInt16 = 1
    private var pieces = Reassembly()

    private(set) lazy var tcp = UserTCP(gateway: self)
    var datagrams: [FlowKey: Datagrams] = [:]
    var echo: EchoSocket?
    /// The Mac's ports that lead to the guest (ForwardedPorts.swift).
    var listeners: [ObjectIdentifier: NWListener] = [:]
    /// Those the system has not closed yet.
    let openPorts = DispatchGroup()
    private(set) var stopped = false

    private var alarm: DispatchSourceTimer?
    private var alarmAt = DispatchTime.distantFuture
    private var routeDue = DispatchTime.now()

    init(queue: DispatchQueue, line: FrameLine, gatewayHost: String, hostNameServer: String?,
         systemNameServer: @escaping @Sendable () -> String? = { UserNetwork.systemNameServer() }) {
        (self.queue, self.line) = (queue, line)
        (self.gatewayHost, self.nameServerOverride) = (gatewayHost, hostNameServer)
        self.systemNameServer = systemNameServer
        netInfo = Self.directory()
        serveNetInfo()
    }

    private static func directory(printer: NetworkPrinter? = nil, folder: String? = nil) -> NetInfoServer {
        NetInfoServer(machine: UserNetwork.guestName, address: UserNetwork.guest, gatewayName: UserNetwork.gatewayName,
                      gateway: UserNetwork.gateway, nameServer: UserNetwork.nameServer, printer: printer, folder: folder)
    }

    private func serveNetInfo() {
        let server = netInfo
        for port in NetInfoServer.ports { services[port] = { NetInfoConnection(server) } }
    }

    /// From now on the guest finds `printer` in the network's NetInfo domain.
    func announce(_ printer: NetworkPrinter) {
        self.printer = printer
        tellAgain()
    }

    /// And finds a folder of the gateway's.
    func announce(folder: String) {
        self.folder = folder
        tellAgain()
    }

    private func tellAgain() {
        netInfo = Self.directory(printer: printer, folder: folder)
        serveNetInfo()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        alarm?.cancel()
        alarm = nil
        listeners.values.forEach { $0.cancel() }
        listeners.removeAll()
        tcp.stop()
        datagrams.values.forEach { $0.connection.forceCancel() }
        datagrams.removeAll()
        echo?.close()
        echo = nil
    }

    /// Connects `peer`, which is there already, to a port of the guest's.
    func call(_ guestPort: UInt16, _ peer: any StreamPeer) {
        guard !stopped else { return peer.close() }
        if alarm == nil { startAlarm() }        // the guest may not have said a word yet
        tcp.call(guestPort, peer)
    }

    // MARK: Frames from the guest

    func input(_ bytes: [UInt8]) {
        guard !stopped, bytes.count >= 14 else { return }
        let frame = Fields(bytes)
        if frame.byte(6) & 1 == 0 { guestMAC = Array(frame[6..<12]) }
        if alarm == nil { startAlarm() }
        switch frame.word(12) {
        case 0x0806: arp(Fields(frame.from(14)))
        case 0x0800: ip(Fields(frame.from(14)))
        default: break
        }
    }

    private func arp(_ packet: Fields) {
        guard packet.count >= 28, packet.word(0) == 1, packet.word(2) == 0x0800, packet.word(6) == 1 else { return }
        let requester = Array(packet[8..<14]), sender = packet.long(14), target = packet.long(24)
        guard target != sender, target != 0, !(target == guestAddress && sender != 0) else { return }
        // Everyone else on the wire is the gateway.
        emitFrame(0x0806, to: requester, length: 28) { reply in
            reply.bytes([0, 1, 8, 0, 6, 4, 0, 2] as [UInt8])
            reply.bytes(UserNetwork.gatewayMAC)
            reply.long(target)
            reply.bytes(requester)
            reply.long(sender)
        }
    }

    private func ip(_ packet: Fields) {
        guard packet.count >= 20, packet.byte(0) >> 4 == 4 else { return }
        let headerLength = Int(packet.byte(0) & 0xF) * 4, total = Int(packet.word(2))
        guard headerLength >= 20, headerLength <= total, total <= packet.count else { return }
        let source = packet.long(12), destination = packet.long(16)
        if source & UserNetwork.mask == UserNetwork.network, source != UserNetwork.gateway, source != UserNetwork.nameServer {
            guestAddress = source
        }
        var body = Fields(packet[headerLength..<total])
        if packet.word(6) & 0x3FFF != 0 {
            guard let whole = pieces.add(packet, body: body.bytes) else { return }
            body = Fields(whole)
        }
        switch packet.byte(9) {
        case 1: icmp(body, from: source, to: destination)
        case 6: tcp.input(body, to: destination)
        case 17: udp(body, from: source, to: destination)
        default: break
        }
    }

    // MARK: Frames to the guest

    /// A frame of `length` bytes behind its Ethernet header, which `body` writes, all of them.
    private func emitFrame(_ type: UInt16, to mac: [UInt8]? = nil, length: Int, _ body: (inout FrameWriter) -> Void) {
        let size = max(60, 14 + length)
        line.append([UInt8](unsafeUninitializedCapacity: size) { memory, count in
            var frame = FrameWriter(UnsafeMutableRawBufferPointer(memory))
            frame.bytes(mac ?? guestMAC)
            frame.bytes(UserNetwork.gatewayMAC)
            frame.word(type)
            body(&frame)
            assert(frame.position == 14 + length)
            frame.zeros(size - frame.position)
            count = size
        })
    }

    /// The most an IP packet of one frame carries.
    static let pieceSize = 1480

    /// One IP packet's frame, or that of the piece of it that begins at `offset`.
    private func emitPiece(_ proto: UInt8, from source: UInt32, to destination: UInt32, offset: Int = 0, more: Bool = false,
                           length: Int, _ body: (inout FrameWriter) -> Void) {
        emitFrame(0x0800, length: 20 + length) { frame in
            let start = frame.position
            frame.word(0x4500)
            frame.word(UInt16(20 + length))
            frame.word(identification)
            frame.word(UInt16(offset / 8) | (more ? 0x2000 : 0))
            frame.byte(64)
            frame.byte(proto)
            frame.word(0)
            frame.long(source)
            frame.long(destination)
            frame.seal(from: start, at: start + 10)
            body(&frame)
        }
    }

    /// An IP packet whose `length` bytes, few enough for one frame, `body` writes in place.
    func emitPacket(_ proto: UInt8, from source: UInt32, to destination: UInt32, length: Int, _ body: (inout FrameWriter) -> Void) {
        identification &+= 1
        emitPiece(proto, from: source, to: destination, length: length, body)
    }

    /// An IP packet of any size, in as many pieces as it takes.
    func emitIP(_ proto: UInt8, from source: UInt32, to destination: UInt32? = nil, _ payload: [UInt8]) {
        identification &+= 1
        var start = 0
        repeat {
            let end = min(payload.count, start + Self.pieceSize)
            emitPiece(proto, from: source, to: destination ?? guestAddress, offset: start, more: end < payload.count,
                      length: end - start) { $0.bytes(payload[start..<end]) }
            start = end
        } while start < payload.count
    }

    typealias Endpoint = (address: UInt32, port: UInt16)

    func emitUDP<Bytes: Collection>(from source: Endpoint, to destination: Endpoint, _ payload: Bytes) where Bytes.Element == UInt8 {
        let length = 8 + payload.count
        // The field has 16 bits; no socket and no service gives more.
        guard length <= 0xFFFF - 20 else { return }
        func write(_ datagram: inout FrameWriter) {
            let start = datagram.position
            datagram.word(source.port)
            datagram.word(destination.port)
            datagram.word(UInt16(length))
            datagram.word(0)
            datagram.bytes(payload)
            // 0 would say that there is no checksum.
            datagram.seal(from: start, at: start + 6,
                          sum: Checksum.pseudoHeader(source.address, destination.address, 17, length), zeroAs: 0xFFFF)
        }
        if length <= Self.pieceSize { return emitPacket(17, from: source.address, to: destination.address, length: length, write) }
        emitIP(17, from: source.address, to: destination.address, [UInt8](unsafeUninitializedCapacity: length) { memory, count in
            var datagram = FrameWriter(UnsafeMutableRawBufferPointer(memory))
            write(&datagram)
            count = length
        })
    }

    // MARK: Time
    //
    // Nothing is looked at regularly. The alarm goes off when the first thing is due, and is
    // moved only for something that is due sooner; what was put off meanwhile finds that out
    // when the alarm goes off for nothing. A quiet network wakes the Mac twice a minute.

    private func startAlarm() {
        let alarm = DispatchSource.makeTimerSource(queue: queue)
        alarm.setEventHandler { [weak self] in self?.alarmWentOff() }
        self.alarm = alarm
        alarmAt = .distantFuture
        wake(at: routeDue)
        alarm.resume()
    }

    /// Sees to it that what is due is looked at at `time`, or before.
    func wake(at time: DispatchTime) {
        guard let alarm, time < alarmAt else { return }
        alarmAt = time
        alarm.schedule(deadline: time, leeway: .milliseconds(5))
    }

    func announceRouteSoon() {
        routeDue = .now()
        wake(at: routeDue)
    }

    private func alarmWentOff() {
        let now = DispatchTime.now()
        alarmAt = .distantFuture
        if now >= routeDue {
            // RFC 1058, 3.3: a router tells its neighbours every 30 seconds; NeXT's
            // protocols/routed.h has the same (SUPPLY_INTERVAL).
            routeDue = now + .seconds(30)
            announceRoute()
        }
        tcp.timePassed(now)
        dropStaleDatagrams(now)
        for next in [routeDue, tcp.nextDeadline, nextDatagramExpiry] {
            if let next { wake(at: next) }
        }
    }
}
