import Foundation
import Testing
@testable import GuestBrowserHost

private let framingMessages: [[UInt8]] = [
    [66], [70], [82], [88], [65], [67], [84, 40], [68, 4], [78, 1],
    [86, 2, 0, 90], [83, 4, 96, 3, 64], [87, 255, 255, 0, 1],
    [72, 4, 96, 3, 64, 4], [77, 1, 0, 20, 0, 30, 2], [75, 1, 0, 0, 65, 0, 0],
    [76, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], [76, 1, 0, 4, 96, 3, 64, 0, 9, 0, 8, 1, 0, 1, 0, 2, 0, 3, 0, 4],
    [85, 0, 3, 97, 98, 99], [85, 0, 0],
    [80, 0, 2, 97, 98, 0, 0, 0, 3, 0, 255, 65],
    [80, 0, 0, 0, 0, 0, 0], [80, 0, 1, 97, 255, 255, 255, 255]
]

@Test func browserFramingPreservesEverySplitAndRetainedMessages() {
    let wire = framingMessages.flatMap { $0 }
    for split in 0...wire.count {
        let service = WebBrowserService()
        var messages: [[UInt8]] = []
        service.consume(Data(wire[..<split])) { messages.append($0) }
        service.consume(Data()) { messages.append($0) }
        service.consume(Data(wire[split...])) { messages.append($0) }
        #expect(messages == framingMessages)
        service.consume(Data([65])) { messages.append($0) }
        #expect(Array(messages.dropLast()) == framingMessages)
        #expect(messages.last == [65])
    }
}

@Test func browserFramingHandlesLargeFilesAndNonzeroDataIndices() {
    let payload = (0..<100_000).map { UInt8(truncatingIfNeeded: $0) }
    let file: [UInt8] = [80, 0, 1, 120, 0, 1, 134, 160] + payload
    let expected = framingMessages + [file] + framingMessages
    let wire = expected.flatMap { $0 }
    for chunk in [1, 1460, 65536, wire.count] {
        let service = WebBrowserService()
        var messages: [[UInt8]] = []
        for start in stride(from: 0, to: wire.count, by: chunk) {
            let bytes = wire[start..<min(start + chunk, wire.count)]
            let padded = Data([0xEE, 0xDD]) + Data(bytes)
            let fragment = padded.dropFirst(2)
            service.consume(fragment) { messages.append($0) }
            #expect(fragment.elementsEqual(bytes))
        }
        #expect(messages == expected)
    }
}

@Test func browserFramingDiscardsInvalidSuffixAndResumes() {
    let service = WebBrowserService()
    var messages: [[UInt8]] = []
    service.consume(Data([65, 0, 66, 85, 0])) { messages.append($0) }
    #expect(messages == [[65]])
    service.consume(Data([85, 0])) { messages.append($0) }
    #expect(messages == [[65]])
    service.consume(Data([1, 120, 70])) { messages.append($0) }
    #expect(messages == [[65], [85, 0, 1, 120], [70]])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_FRAMING_BENCHMARK"] == "1"))
func browserFramingBenchmark() {
    let count = 65_536
    for command: [UInt8] in [[65], [75, 1, 0, 0, 65, 0, 0]] {
        let wire = Array(repeating: command, count: count).flatMap { $0 }
        for chunk in [1460, 65536, wire.count] {
            let fragments = stride(from: 0, to: wire.count, by: chunk).map {
                Data(wire[$0..<min($0 + chunk, wire.count)])
            }
            var samples: [Double] = []
            for sample in 0..<8 {
                let service = WebBrowserService()
                var delivered: [[UInt8]] = []
                delivered.reserveCapacity(count)
                let start = ProcessInfo.processInfo.systemUptime
                for fragment in fragments {
                    service.consume(fragment) { delivered.append($0) }
                }
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                #expect(delivered.count == count)
                #expect(delivered.allSatisfy { $0 == command })
                if sample > 0 { samples.append(elapsed) }
            }
            print("FRAMING width=\(command.count) chunk=\(chunk) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
        }
    }
}
