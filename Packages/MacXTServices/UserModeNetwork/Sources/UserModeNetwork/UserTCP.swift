// The gateway's TCP: the table of connections, the segments that arrive without one, and how
// a segment is written. From CLEANROOM_II.md, section 4.13.
// Manual: RFC 793 (TCP: the header, the answers to segments no connection takes). Which parts of
//   it the gateway speaks to the guest is specified in 4.13.
import Foundation
import Network

/// A segment's header, as far as the gateway goes by it.
struct SegmentHeader {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let fin = Flags(rawValue: 0x01)
        static let syn = Flags(rawValue: 0x02)
        static let rst = Flags(rawValue: 0x04)
        static let psh = Flags(rawValue: 0x08)
        static let ack = Flags(rawValue: 0x10)
    }

    var sequence: UInt32
    var acknowledgement: UInt32
    var flags: Flags
    var window: Int
}

/// The guest's TCP, terminated at the gateway: each guest connection becomes a `Flow` that
/// speaks TCP to the guest and plain byte streams to its peer.
final class UserTCP {
    typealias Key = Gateway.FlowKey

    /// The gateway owns this and outlives it.
    private unowned let gateway: Gateway
    private var flows: [Key: Flow] = [:]
    /// The gateway's own port in the last connection it made to the guest.
    private var ownPort = UInt16.random(in: 49_152...65_535)

    init(gateway: Gateway) { self.gateway = gateway }

    var queue: DispatchQueue { gateway.queue }

    func stop() {
        let all = flows.values
        flows.removeAll()
        all.forEach { $0.abandon() }
    }

    func forget(_ flow: Flow) {
        if flows[flow.key] === flow { flows[flow.key] = nil }
    }

    // MARK: Time

    var nextDeadline: DispatchTime? { flows.values.compactMap(\.deadline).min() }
    func wake(at time: DispatchTime) { gateway.wake(at: time) }

    func timePassed(_ now: DispatchTime) {
        for flow in Array(flows.values) where flow.deadline.map({ now >= $0 }) == true { flow.timedOut() }
    }

    // MARK: Segments

    /// One segment to the guest. The most it is told to send at once is `segmentSize`, if given.
    func send(_ key: Key, _ header: SegmentHeader, segmentSize: UInt16? = nil, _ payload: ArraySlice<UInt8> = []) {
        let optionLength = segmentSize == nil ? 0 : 4, length = 20 + optionLength + payload.count
        let guest = gateway.guestAddress
        gateway.emitPacket(6, from: key.address, to: guest, length: length) { segment in
            let start = segment.position
            segment.word(key.port)
            segment.word(key.guestPort)
            segment.long(header.sequence)
            segment.long(header.acknowledgement)
            segment.byte(UInt8(20 + optionLength) << 2)
            segment.byte(header.flags.rawValue)
            segment.word(UInt16(clamping: header.window))
            segment.long(0)                             // the checksum, and no urgent data
            if let segmentSize {
                segment.word(0x0204)
                segment.word(segmentSize)
            }
            segment.bytes(payload)
            segment.seal(from: start, at: start + 16, sum: Checksum.pseudoHeader(key.address, guest, 6, length))
        }
    }

    /// A segment from the guest, addressed to `destination`.
    func input(_ segment: Fields, to destination: UInt32) {
        guard segment.count >= 20 else { return }
        let headerLength = Int(segment.byte(12) >> 4) * 4
        guard headerLength >= 20, headerLength <= segment.count else { return }
        let key = Key(guestPort: segment.word(0), address: destination, port: segment.word(2))
        let header = SegmentHeader(sequence: segment.long(4), acknowledgement: segment.long(8),
                                   flags: .init(rawValue: segment.byte(13)), window: Int(segment.word(14)))
        let payload = segment.from(headerLength)
        let opening = header.flags.contains(.syn) && !header.flags.contains(.ack)
        let segmentSize = min(max(Self.segmentSize(in: Fields(segment[20..<headerLength])) ?? 536, 64), 1460)

        if let flow = flows[key] {
            guard opening, flow.state == .established else { return flow.input(header, payload, segmentSize: segmentSize) }
            flow.close(reset: false)        // the guest has started over on the same ports
        }
        guard !header.flags.contains(.rst) else { return }
        guard opening, let peer = peer(for: key) else { return refuse(key, header, payload.count) }
        start(Flow(owner: self, key: key, peer: peer, opening: header, segmentSize: segmentSize))
    }

    /// Connects `peer` to a port of the guest's: here the gateway is the one that calls.
    func call(_ guestPort: UInt16, _ peer: any StreamPeer) {
        var key: Key
        repeat {
            ownPort = ownPort == 65_535 ? 49_152 : ownPort + 1
            key = Key(guestPort: guestPort, address: UserNetwork.gateway, port: ownPort)
        } while flows[key] != nil
        start(Flow(owner: self, key: key, peer: peer))
    }

    private func start(_ flow: Flow) {
        flows[flow.key] = flow
        flow.connect()
    }

    /// RFC 793, page 36: a reset that the sender of the segment will believe.
    private func refuse(_ key: Key, _ header: SegmentHeader, _ length: Int) {
        if header.flags.contains(.ack) {
            send(key, SegmentHeader(sequence: header.acknowledgement, acknowledgement: 0, flags: .rst, window: 0))
        } else {
            let consumed = UInt32(length) + (header.flags.isDisjoint(with: [.syn, .fin]) ? 0 : 1)
            send(key, SegmentHeader(sequence: 0, acknowledgement: header.sequence &+ consumed, flags: [.rst, .ack], window: 0))
        }
    }

    private func peer(for key: Key) -> (any StreamPeer)? {
        if key.address == UserNetwork.gateway, let make = gateway.services[key.port] { return ServicePeer(make()) }
        guard let host = gateway.host(for: key.address), let port = NWEndpoint.Port(rawValue: key.port) else { return nil }
        return SocketPeer(host: host, port: port)
    }

    /// The largest segment the guest takes, if its options say.
    private static func segmentSize(in options: Fields) -> Int? {
        var at = 0, found: Int?
        while at < options.count, options.byte(at) != 0 {
            guard options.byte(at) != 1 else { at += 1; continue }
            if options.byte(at) == 2, at + 3 < options.count { found = Int(options.word(at + 2)) }
            at += max(2, at + 1 < options.count ? Int(options.byte(at + 1)) : 0)
        }
        return found
    }
}
