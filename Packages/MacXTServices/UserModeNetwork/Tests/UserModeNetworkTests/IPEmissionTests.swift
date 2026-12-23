import Foundation
import Testing
@testable import UserModeNetwork

private func expectedIPFrames(_ payload: [UInt8], id: UInt16, proto: UInt8 = 17,
                              target: UInt32 = UserNetwork.guest) -> [[UInt8]] {
    func word(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
    func address(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    return stride(from: 0, to: max(1, payload.count), by: 1480).map { start in
        let end = min(payload.count, start + 1480)
        var header = [UInt8](arrayLiteral: 0x45, 0) + word(20 + end - start) + word(Int(id))
        header += word(start / 8 | (end < payload.count ? 0x2000 : 0)) + [64, proto, 0, 0]
        header += address(UserNetwork.gateway) + address(target)
        var sum = 0
        for i in stride(from: 0, to: 20, by: 2) { sum += Int(header[i]) * 256 + Int(header[i + 1]) }
        while sum > 65535 { sum = (sum & 65535) + (sum >> 16) }
        header.replaceSubrange(10..<12, with: word(sum ^ 65535))
        var frame = [UInt8](repeating: 255, count: 6) + [0x02, 0x4D, 0x58, 0x54, 0, 1, 8, 0] + header
        frame += payload[start..<end]
        frame += repeatElement(0, count: max(0, 60 - frame.count))
        return frame
    }
}

@Test func ipEmissionPreservesWireBytesAndRetainedFrames() {
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    var retained: [[UInt8]] = [], expected: [[UInt8]] = []
    var id: UInt16 = 1
    for size in [0, 1, 25, 26, 27, 1479, 1480, 1481, 2960, 2961, 65515] {
        for explicit in [false, true] {
            let payload = (0..<size).map { UInt8(truncatingIfNeeded: $0 * 37 + size) }
            let target: UInt32 = explicit ? 0xC000_0201 : UserNetwork.guest
            let proto: UInt8 = explicit ? 6 : 17
            network.queue.sync { network.engine.emitIP(proto, from: UserNetwork.gateway, to: explicit ? target : nil, payload) }
            id &+= 1
            expected += expectedIPFrames(payload, id: id, proto: proto, target: target)
            while let frame = network.receive() { retained.append(frame) }
            #expect(retained == expected)
        }
    }
    #expect(network.counts.received == expected.count)
    #expect(network.counts.sent == 0)
}

@Test func ipEmissionPreservesQueueLimitAndIdentificationWrap() {
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    network.queue.sync {
        for _ in 0..<65536 { network.engine.emitIP(17, from: UserNetwork.gateway, []) }
    }
    for index in 0..<512 {
        #expect(network.receive() == expectedIPFrames([], id: UInt16(index + 2)).first)
    }
    #expect(network.receive() == nil)
    network.queue.sync { network.engine.emitIP(17, from: UserNetwork.gateway, [9]) }
    #expect(network.receive() == expectedIPFrames([9], id: 2).first)
    #expect(network.receive() == nil)
    #expect(network.counts.received == 513)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_IP_EMISSION_BENCHMARK"] == "1"))
func ipEmissionBenchmark() {
    let rounds = 4096
    for size in [32, 1460, 8192] {
        let payload = (0..<size).map { UInt8(truncatingIfNeeded: $0 * 37) }
        let expected = (0..<rounds).flatMap { expectedIPFrames(payload, id: UInt16($0 + 2)) }
        var samples: [Double] = []
        for sample in 0..<8 {
            let network = UserNetwork(nameServer: "127.0.0.1")
            var output: [[UInt8]] = []
            output.reserveCapacity(expected.count)
            let elapsed = network.queue.sync {
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<rounds {
                    network.engine.emitIP(17, from: UserNetwork.gateway, payload)
                    while let frame = network.receive() { output.append(frame) }
                }
                return (ProcessInfo.processInfo.systemUptime - start) * 1000
            }
            #expect(output == expected)
            #expect(network.counts.received == expected.count)
            network.stop()
            if sample > 0 { samples.append(elapsed) }
        }
        print("IP_EMISSION bytes=\(size) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
