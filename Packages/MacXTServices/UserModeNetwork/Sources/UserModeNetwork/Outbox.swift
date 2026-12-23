// What one connection has for the guest: the bytes, and which of them it has been sent and has
// acknowledged. From CLEANROOM_II.md, section 4.13.
// Manual: RFC 793, section 3.2 (the send sequence space: SND.UNA, SND.NXT) and 3.3 (sequence
//   numbers are compared modulo 2^32).
import Foundation

/// The send side of a connection as positions in its stream: byte 0 is the first one, and the
/// end of the stream takes a position of its own behind the last. Sequence numbers are only
/// what these are called on the wire.
///
///     0 ... acknowledged ... next ... highest ... end
///           |<------ held (retained) ----------->|
struct Outbox {
    /// The sequence number of the first held byte.
    private(set) var acknowledged: UInt32
    /// How many positions from there have been sent since the last going back, and ever.
    private(set) var sent = 0
    private var everSent = 0
    /// The held bytes are those of `storage` from `head` on.
    private var storage: [UInt8] = []
    private var head = 0
    private(set) var ended = false
    private(set) var endAcknowledged = false

    init(first: UInt32) { acknowledged = first }

    /// Bytes held, sent or not, that the guest has not acknowledged.
    var count: Int { storage.count - head }
    var isEmpty: Bool { count == 0 }
    var next: UInt32 { acknowledged &+ UInt32(sent) }
    var hasUnacknowledged: Bool { sent > 0 }

    mutating func append(_ data: Data) { storage.append(contentsOf: data) }
    mutating func end() { ended = true }

    /// The next bytes to send, `most` at most, none beyond `window` held positions; nil if there
    /// are none to send now. They count as sent.
    mutating func take(atMost most: Int, window: Int) -> (bytes: ArraySlice<UInt8>, last: Bool)? {
        let size = min(most, count - sent, window - sent)
        guard size > 0 else { return nil }
        let start = head + sent
        advance(size)
        return (storage[start..<start + size], sent == count)
    }

    /// Whether the end of the stream is what is to be sent now. It counts as sent.
    mutating func takeEnd() -> Bool {
        guard ended, !endAcknowledged, sent == count else { return false }
        advance(1)
        return true
    }

    private mutating func advance(_ size: Int) {
        sent += size
        everSent = max(everSent, sent)
    }

    /// Sends everything again from the first byte the guest has not acknowledged.
    mutating func goBack() { sent = 0 }

    enum Acknowledgement { case new, repeated, meaningless }

    /// The guest expects `sequence` next.
    mutating func acknowledge(_ sequence: UInt32) -> Acknowledgement {
        let newly = Int(Int32(bitPattern: sequence &- acknowledged))
        guard newly != 0 else { return .repeated }
        guard newly > 0, newly <= everSent else { return .meaningless }
        if newly > count { endAcknowledged = true }
        head += min(newly, count)
        // Now and then the acknowledged bytes are dropped: never more work than they were.
        if head == storage.count {
            storage.removeAll(keepingCapacity: storage.count <= 1 << 18)
            head = 0
        } else if head >= 1 << 16, head >= storage.count - head {
            storage.removeFirst(head)
            head = 0
        }
        acknowledged = sequence
        sent = max(0, sent - newly)
        everSent -= newly
        return .new
    }
}
