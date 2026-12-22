import Testing
@testable import MB8795Ethernet

/// The definition of the CRC, a bit at a time, against the tables: every length around the eight
/// bytes of a step, and the longest frame.
@Test func theCheckSequenceIsTheStandardsAtEveryLength() {
    for length in Array(0...140) + [1513, 1514, 1518] {
        let frame = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 113 ^ $0 >> 3 ^ length) }
        let padded = frame + [UInt8](repeating: 0, count: max(0, 60 - length))
        var remainder: UInt32 = 0xFFFF_FFFF
        for byte in padded {
            for bit in 0..<8 {
                let feedback = (remainder ^ UInt32(byte >> bit)) & 1 != 0
                remainder = remainder >> 1 ^ (feedback ? 0xEDB8_8320 : 0)
            }
        }
        let sequence = [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: ~remainder >> $0) }
        #expect(FrameCheck.complete(frame) == padded + sequence)
    }
}

@Test func theNodeAddressIsKeptByteForByte() {
    var match = AddressMatch()
    let node: [UInt8] = [0x00, 0x11, 0x22, 0xF3, 0x44, 0x55]
    for index in 0..<6 { match[index] = 9 }
    for index in [3, 0, 5, 1, 4, 2] { match[index] = node[index] }
    #expect((0..<6).map { match[$0] } == node)
    match.mode = 1
    #expect(match.takes(node) && !match.takes(Array(node[..<5])) && !match.takes(node[..<5] + [0x56]))
    match.mode = 0x11
    #expect(match.takes(node[..<5] + [0x56]) && !match.takes(node[..<4] + [0x45, 0x55]))
}

/// A fast link waits for buffers from when it was first found without them; having looked once
/// it waits anew, and a slow link does not wait at all.
@Test func aLinkWaitsForBuffersOnlyWhenItIsFast() {
    var pacing = Pacing()
    let slow = pacing.mayLook(now: 0, buffersReady: false)
    pacing.megabitsPerSecond = 1000
    let looks = [100, 599, 600, 601, 1100, 1101].map { pacing.mayLook(now: $0, buffersReady: false) }
    #expect(slow && looks == [false, false, true, false, false, true])
    let waiting = pacing.mayLook(now: 2000, buffersReady: false), rest = pacing.rest(after: true, now: 2100)
    #expect(!waiting && rest == 400)            // what is left of the 500
    let ready = pacing.mayLook(now: 2100, buffersReady: true), next = pacing.rest(after: true, now: 2100)
    #expect(ready && next == pacing.pace)
}
