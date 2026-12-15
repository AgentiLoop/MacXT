import Foundation
import Testing
@testable import PostScriptPrinting

private final class LineProbe: @unchecked Sendable {
    var replies: [UInt8] = []
    var jobs: [Data] = []
    var closes = 0

    func service() -> PostScriptPrintService {
        let service = PostScriptPrintService { job, _ in self.jobs.append(job.data) }
        service.opened(send: { self.replies.append(contentsOf: $0) }, close: { self.closes += 1 })
        return service
    }
}

private func lineUpload(length: Int) -> Data {
    let digits = String(repeating: "0", count: length - 4) + "2"
    return Data([3]) + Data("\(digits) f\n%!".utf8) + Data([0])
}

@Suite(.serialized) struct LPDLineTests {
    @Test func preservesEverySplitAndMaximumLine() {
        for length in [4, 1023, 1024] {
            let transfer = Data([2]) + Data("lp\n".utf8) + lineUpload(length: length)
            for split in 0...transfer.count {
                let probe = LineProbe(), service = probe.service()
                service.received(transfer[..<split])
                service.received(Data())
                service.received(transfer[split...])
                #expect(probe.replies == [0, 0, 0])
                #expect(probe.closes == 0)
                service.received(Data([2]) + Data("10 c\nHh\nPu\nof\n\n".utf8) + Data([0]))
                #expect(probe.jobs == [Data("%!".utf8)])
                #expect(probe.replies == [0, 0, 0, 0])
                service.closed()
            }
        }
    }

    @Test func rejectsOverlongLinesBeforeNewline() {
        for split in [0, 1, 1023, 1024, 1025] {
            let probe = LineProbe(), service = probe.service()
            service.received(Data([2]) + Data("lp\n".utf8))
            let header = lineUpload(length: 1025).prefix(1025)
            service.received(header[..<split])
            service.received(header[split...])
            #expect(probe.replies == [0, 1])
            #expect(probe.closes == 1)
            service.received(Data([10, 0]))
            #expect(probe.replies == [0, 1])
            #expect(probe.jobs.isEmpty)
            service.closed()
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_LPD_LINE_BENCHMARK"] == "1"))
    func lineScanningBenchmark() {
        for length in [4, 1024] {
            var transfer = Data([2]) + Data("lp\n".utf8)
            for _ in 0..<256 { transfer += lineUpload(length: length) + Data([1, 10]) }
            for chunk in [1460, transfer.count] {
                let fragments = stride(from: 0, to: transfer.count, by: chunk).map {
                    transfer[$0..<min($0 + chunk, transfer.count)]
                }
                var samples: [Double] = []
                for run in 0..<8 {
                    let probe = LineProbe(), service = probe.service()
                    let start = ProcessInfo.processInfo.systemUptime
                    for fragment in fragments { service.received(fragment) }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    #expect(probe.replies == [UInt8](repeating: 0, count: 769))
                    #expect(probe.jobs.isEmpty)
                    #expect(probe.closes == 0)
                    service.closed()
                    if run > 0 { samples.append(elapsed) }
                }
                print("LPD LINE length=\(length) chunk=\(chunk) median_ms=\(samples.sorted()[3]) samples=\(samples)")
            }
        }
    }
}
