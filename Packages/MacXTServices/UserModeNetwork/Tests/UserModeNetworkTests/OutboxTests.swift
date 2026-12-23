import Foundation
import Testing
@testable import UserModeNetwork

/// The outbox against a plain model of a stream: random appends, sends, acknowledgements (new,
/// repeated, beyond what was sent) and goings back, with sequence numbers that pass 2^32.
@Test func outboxIsAStreamWithAPlaceInIt() {
    var state: UInt64 = 0x4E65_5854
    func random(_ limit: Int) -> Int {
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        return Int((state &* 0x2545_F491_4F6C_DD1D) >> 33) % limit
    }
    for round in 0..<200 {
        let first: UInt32 = round % 2 == 0 ? 0xFFFF_FF00 : UInt32(random(1 << 30))
        var outbox = Outbox(first: first)
        var stream: [UInt8] = [], acknowledged = 0, next = 0, highest = 0, ended = false
        for _ in 0..<300 {
            switch random(7) {
            case 0 where !ended:
                let data = (0..<random(20_000)).map { UInt8(truncatingIfNeeded: $0 &+ stream.count) }
                outbox.append(Data(data))
                stream += data
            case 1 where random(30) == 0:
                outbox.end()
                ended = true
            case 2:
                outbox.goBack()
                next = acknowledged
            case 3, 4:
                let window = random(30_000), most = 1 + random(1460)
                let size = min(most, stream.count - next, acknowledged + window - next)
                let taken = outbox.take(atMost: most, window: window)
                #expect((taken == nil) == (size <= 0))
                if let taken {
                    #expect(taken.bytes.elementsEqual(stream[next..<next + size]) && taken.last == (next + size == stream.count))
                    next += size
                }
            case 5:
                let due = ended && next == stream.count
                #expect(outbox.takeEnd() == due)
                if due { next += 1 }
            default:
                let place = random(4) == 0 ? acknowledged + random(3) : acknowledged + random(highest - acknowledged + 2)
                let answer = outbox.acknowledge(first &+ UInt32(place))
                if place == acknowledged { #expect(answer == .repeated) } else if place > highest { #expect(answer == .meaningless) } else {
                    #expect(answer == .new)
                    acknowledged = place
                    next = max(next, place)
                }
            }
            highest = max(highest, next)
            #expect(outbox.acknowledged == first &+ UInt32(acknowledged) && outbox.next == first &+ UInt32(next))
            #expect(outbox.count == max(0, stream.count - acknowledged) && outbox.hasUnacknowledged == (next > acknowledged))
            #expect(outbox.endAcknowledged == (acknowledged > stream.count))
        }
    }
}
