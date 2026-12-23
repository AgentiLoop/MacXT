// IP packets of the guest's that came in pieces. From CLEANROOM_II.md, section 4.3.
// Manual: RFC 791 (sections 2.3 and 3.2).

/// Puts packets together. Few are open at a time, and the oldest gives way: a piece lost on a wire
/// of no length means that the guest gave the packet up.
struct Reassembly {
    static let mostOpen = 8

    private struct Key: Equatable { let source: UInt32, destination: UInt32, proto: UInt8, identification: UInt16 }
    private struct Packet {
        let key: Key
        var pieces: [(start: Int, bytes: [UInt8])] = []
        /// Known once the last piece is there.
        var length: Int?
        var count = 0
    }
    private var open: [Packet] = []

    /// Takes the body of a piece of `packet`, whose header is whole; answers the packet's body when this
    /// was the piece missing.
    mutating func add(_ packet: Fields, body: ArraySlice<UInt8>) -> [UInt8]? {
        let key = Key(source: packet.long(12), destination: packet.long(16), proto: packet.byte(9), identification: packet.word(4))
        let start = Int(packet.word(6) & 0x1FFF) * 8, more = packet.word(6) & 0x2000 != 0, end = start + body.count
        // All but the last are of whole eights.
        guard !body.isEmpty, !more || body.count % 8 == 0, end <= 0xFFFF else { return nil }
        let index = open.firstIndex { $0.key == key } ?? {
            if open.count == Self.mostOpen { open.removeFirst() }
            open.append(Packet(key: key))
            return open.count - 1
        }()
        if open[index].pieces.contains(where: { $0.start == start && $0.bytes.count == body.count }) { return nil }
        // Pieces that do not fit together are of no packet.
        guard !open[index].pieces.contains(where: { $0.start < end && start < $0.start + $0.bytes.count }),
              open[index].length.map({ more && end <= $0 }) ?? (more || !open[index].pieces.contains { $0.start >= end }) else {
            open.remove(at: index)
            return nil
        }
        open[index].pieces.append((start, Array(body)))
        open[index].count += body.count
        if !more { open[index].length = end }
        guard open[index].count == open[index].length else { return nil }
        return open.remove(at: index).pieces.sorted { $0.start < $1.start }.flatMap(\.bytes)
    }
}
