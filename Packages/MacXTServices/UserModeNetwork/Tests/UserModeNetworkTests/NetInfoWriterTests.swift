import Foundation
import Testing
@testable import UserModeNetwork

private func words(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) } }
}

private func text(_ value: String) -> [UInt8] {
    let bytes = Array(value.utf8)
    return words([UInt32(bytes.count)]) + bytes + Array(repeating: 0, count: (4 - bytes.count % 4) % 4)
}

private func request(_ program: UInt32, _ procedure: UInt32, _ arguments: [UInt8] = []) -> [UInt8] {
    words([0xFEDC_BA98, 0, 2, program, 2, procedure, 0, 0, 0, 0]) + arguments
}

private func response(_ body: [UInt8]) -> [UInt8] { words([0xFEDC_BA98, 1, 0, 0, 0, 0]) + body }
private func framed(_ bytes: [UInt8]) -> [UInt8] { words([0x8000_0000 | UInt32(bytes.count)]) + bytes }

private func fixtures(_ machine: String) -> [(call: [UInt8], reply: [UInt8])] {
    let who = text(machine) + text("") + words([1, 10, 0, 2, 2])
    let properties = words([0, 5, 1, 3])
        + text("name") + words([1]) + text(machine)
        + text("ip_address") + words([1]) + text("10.0.2.15")
        + text("serves") + words([1]) + text("\(machine)/local")
    let indirect = words([100_026, 1, 1, 0])
    return [
        (request(100_026, 1), response(who)),
        (request(200_100_000, 7, words([5, 1])), response(properties)),
        (request(100_000, 5, indirect), response(words([111, UInt32(who.count)]) + who)),
        (request(200_100_001, 4), response(words([0, 1]) + text("network") + words([987, 987, 0])))
    ]
}

@Test func netInfoWriterPreservesUTF8PaddingAndOwnedReplies() {
    for machine in ["", "a", "ab", "abc", "abcd", "é", "雪", "🖥️", String(repeating: "x", count: 257)] {
        let server = NetInfoServer(machine: machine, address: 0x0A00_020F,
                                   gatewayName: "mac", gateway: 0x0A00_0202, nameServer: 0x0A00_0203)
        let cases = fixtures(machine)
        let replies = cases.map { server.reply(to: $0.call) }
        for (index, fixture) in cases.enumerated() { #expect(replies[index] == fixture.reply) }
        var buffer: [UInt8] = cases.flatMap { framed($0.call) } + [0x80, 0, 0]
        let saved = buffer
        let batch = server.replies(in: &buffer)
        #expect(batch == cases.flatMap { framed($0.reply) })
        #expect(buffer == [0x80, 0, 0])
        #expect(saved == cases.flatMap { framed($0.call) } + [0x80, 0, 0])
        // Later serialization and mutation of a returned buffer cannot alter earlier replies.
        var another = server.reply(to: cases[0].call)!
        another[0] ^= 0xFF
        #expect(replies[0] == cases[0].reply)
        #expect(another != replies[0])
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NETINFO_WRITER_BENCHMARK"] == "1"))
func netInfoWriterBenchmark() {
    let rounds = 4096
    for length in [4, 257] {
        let machine = String(repeating: "x", count: length)
        let server = NetInfoServer(machine: machine, address: 0x0A00_020F,
                                   gatewayName: "mac", gateway: 0x0A00_0202, nameServer: 0x0A00_0203)
        let cases = fixtures(machine)
        for batched in [false, true] {
            let calls = (0..<rounds).flatMap { framed(cases[$0 % cases.count].call) }
            let expected = (0..<rounds).flatMap { framed(cases[$0 % cases.count].reply) }
            var samples: [Double] = []
            for sample in 0..<8 {
                var buffer = calls
                var replies: [[UInt8]] = []
                replies.reserveCapacity(rounds)
                let start = ProcessInfo.processInfo.systemUptime
                if batched {
                    replies.append(server.replies(in: &buffer))
                } else {
                    for index in 0..<rounds { replies.append(server.reply(to: cases[index % cases.count].call) ?? []) }
                }
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                if batched {
                    #expect(buffer.isEmpty)
                    #expect(replies == [expected])
                } else {
                    #expect(replies.count == rounds)
                    for index in replies.indices { #expect(replies[index] == cases[index % cases.count].reply) }
                }
                if sample > 0 { samples.append(elapsed) }
            }
            print("NETINFO_WRITER length=\(length) batched=\(batched) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
        }
    }
}
