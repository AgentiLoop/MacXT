import Foundation
import Testing
@testable import UserModeNetwork

private func word(_ value: UInt32) -> [UInt8] {
    [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
}

private func opaque(_ bytes: [UInt8]) -> [UInt8] {
    word(UInt32(bytes.count)) + bytes + Array(repeating: 0, count: (4 - bytes.count % 4) % 4)
}

private let readerServer = NetInfoServer(machine: "next", address: 0x0A07_0414,
                                        gatewayName: "mac", gateway: 0x0A07_0401, nameServer: 0x0A07_0435)

private func call(_ xid: UInt32, credential: [UInt8], verifier: [UInt8], indirect: Bool) -> [UInt8] {
    let header = [xid, 0, 2, indirect ? 100_000 : 200_100_000, 2, indirect ? 5 : 0].flatMap { word($0) }
    let authentication = word(1) + opaque(credential) + word(2) + opaque(verifier)
    let arguments = indirect ? word(200_100_001) + word(1) + word(3) + opaque(opaque(Array("network".utf8))) : []
    return header + authentication + arguments
}

private func answer(_ xid: UInt32, indirect: Bool) -> [UInt8] {
    let header: [UInt32] = [xid, 1, 0, 0, 0, 0]
    return header.flatMap { word($0) } + (indirect ? [986, 12, 0, 987, 987].flatMap { word(UInt32($0)) } : [])
}

private func record(_ bytes: [UInt8]) -> [UInt8] { word(0x8000_0000 | UInt32(bytes.count)) + bytes }

@Test func netInfoReaderAuthenticationAndNestedBounds() {
    for size in [0, 1, 2, 3, 4, 255, 256, 4095, 4096] {
        for indirect in [false, true] {
            let credential = (0..<size).map { UInt8(truncatingIfNeeded: $0) }
            let request = call(UInt32(size), credential: credential, verifier: [9, 8, 7], indirect: indirect)
            let expected = answer(UInt32(size), indirect: indirect)
            #expect(readerServer.reply(to: request) == expected)
            var batch = record(call(99, credential: [], verifier: [], indirect: false)) + record(request)
            let retained = batch
            #expect(readerServer.replies(in: &batch) == record(answer(99, indirect: false)) + record(expected))
            #expect(batch.isEmpty)
            #expect(retained.suffix(request.count) == request[...])
            // Missing authentication bytes or nested argument bytes cannot form a successful reply.
            let required = indirect ? request.count : request.count - 1 // final verifier padding is currently optional
            for cut in 0..<required {
                #expect(readerServer.reply(to: Array(request.prefix(cut))) == nil)
            }
        }
    }
    #expect(readerServer.reply(to: call(1, credential: Array(repeating: 7, count: 4097), verifier: [], indirect: false)) == nil)
    #expect(readerServer.reply(to: call(2, credential: [], verifier: Array(repeating: 7, count: 4097), indirect: false)) == nil)
    // Preserve the reader's existing acceptance of absent final opaque padding.
    let unpadded = call(3, credential: [], verifier: [7], indirect: false).dropLast(3)
    #expect(readerServer.reply(to: Array(unpadded)) == answer(3, indirect: false))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NETINFO_READER_BENCHMARK"] == "1"))
func netInfoReaderBenchmark() {
    let rounds = 4096
    for size in [0, 256, 4096] {
        for indirect in [false, true] {
            let request = call(7, credential: Array(repeating: 0xA5, count: size),
                               verifier: Array(repeating: 0x5A, count: size), indirect: indirect)
            let expected = answer(7, indirect: indirect)
            for batched in [false, true] {
                let records = Array(repeating: record(request), count: rounds).flatMap { $0 }
                let expectedRecords = Array(repeating: record(expected), count: rounds).flatMap { $0 }
                var samples: [Double] = []
                for sample in 0..<8 {
                    var buffer = records
                    var replies: [[UInt8]] = []
                    replies.reserveCapacity(rounds)
                    let start = ProcessInfo.processInfo.systemUptime
                    if batched {
                        replies.append(readerServer.replies(in: &buffer))
                    } else {
                        for _ in 0..<rounds { replies.append(readerServer.reply(to: request) ?? []) }
                    }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    if batched {
                        #expect(buffer.isEmpty)
                        #expect(replies == [expectedRecords])
                    } else {
                        #expect(replies.count == rounds)
                        #expect(replies.allSatisfy { $0 == expected })
                    }
                    if sample > 0 { samples.append(elapsed) }
                }
                print("NETINFO_READER size=\(size) indirect=\(indirect) batched=\(batched) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
            }
        }
    }
}
