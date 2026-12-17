import Foundation
import Testing
@testable import UserModeNetwork

/// RFC 1071 one's-complement sum, a byte pair at a time, as the oracle.
private func referenceChecksum(_ data: [UInt8], sum initial: UInt32 = 0) -> UInt16 {
    var sum = UInt64(initial)
    var i = 0
    while i + 1 < data.count { sum += UInt64(data[i]) << 8 | UInt64(data[i + 1]); i += 2 }
    if i < data.count { sum += UInt64(data[i]) << 8 }
    while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
    return ~UInt16(sum)
}

@Test func internetChecksumMatchesTheReference() {
    var state: UInt64 = 5
    for length in [0, 1, 2, 3, 20, 21, 63, 64, 65, 1499, 1500, 9000, 65_535] {
        let data: [UInt8] = (0..<length).map { _ in state = state &* 6364136223846793005 &+ 1; return UInt8(truncatingIfNeeded: state >> 35) }
        for initial: UInt32 in [0, 0x1234, 0x3_FFFC] {
            #expect(UserNetwork.checksum(data, sum: initial) == referenceChecksum(data, sum: initial))
            if length > 1 {
                #expect(UserNetwork.checksum(data[1...], sum: initial) == referenceChecksum(Array(data[1...]), sum: initial))
            }
        }
    }
    // All ones stays within range; the RFC 1071 example sums to $DDF2, so its checksum is $220D.
    #expect(UserNetwork.checksum([UInt8](repeating: 0xFF, count: 65_535)) == referenceChecksum([UInt8](repeating: 0xFF, count: 65_535)))
    #expect(UserNetwork.checksum([0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]) == 0x220D)
}
private final class ChecksumStream: Sequence, IteratorProtocol {
    let bytes: [UInt8]
    var consumed = 0
    var iterations = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }
    func makeIterator() -> ChecksumStream { iterations += 1; return self }
    func next() -> UInt8? {
        guard consumed < bytes.count else { return nil }
        defer { consumed += 1 }
        return bytes[consumed]
    }
}

@Test func internetChecksumStreamsMatchContiguousStorage() {
    for length in [0, 1, 2, 3, 20, 65_535, 131_074, 131_075, 131_076] {
        let data = [UInt8](repeating: 0xFF, count: length)
        for initial: UInt32 in [0, 0xFFFF, 0x1_FFFF, .max] {
            let expected = referenceChecksum(data, sum: initial)
            let stream = ChecksumStream(data)
            #expect(UserNetwork.checksum(stream, sum: initial) == expected)
            #expect(stream.consumed == length)
            #expect(stream.iterations == 1)
            #expect(UserNetwork.checksum(data.lazy.map { $0 }, sum: initial) == expected)
            #expect(UserNetwork.checksum(data, sum: initial) == expected)
        }
    }
    var state: UInt64 = 13
    let data: [UInt8] = (0..<4097).map { _ in
        state = state &* 6364136223846793005 &+ 1
        return UInt8(truncatingIfNeeded: state >> 35)
    }
    for offset in 0..<4 {
        let bytes = Array(data.dropFirst(offset))
        let expected = referenceChecksum(bytes, sum: .max)
        #expect(UserNetwork.checksum(ChecksumStream(bytes), sum: .max) == expected)
        #expect(UserNetwork.checksum(data.dropFirst(offset), sum: .max) == expected)
    }
}



@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NET_BENCHMARK"] == "1"))
func internetChecksumBenchmark() {
    var packet = (0..<1500).map { UInt8(truncatingIfNeeded: $0 &* 131) }
    var total = 0
    let start = ProcessInfo.processInfo.systemUptime
    for n in 0..<100_000 {
        packet[n % 1500] &+= 1          // a different packet each time: nothing to hoist out of the loop
        total &+= Int(UserNetwork.checksum(packet, sum: UInt32(n & 0xFFFF)))
    }
    print(String(format: "NET BENCH checksum %.6f s total %d", ProcessInfo.processInfo.systemUptime - start, total))
}
