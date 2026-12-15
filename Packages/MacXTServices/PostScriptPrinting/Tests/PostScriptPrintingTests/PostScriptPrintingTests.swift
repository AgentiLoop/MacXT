import Foundation
import Testing
@testable import PostScriptPrinting

private final class PrintProbe: @unchecked Sendable {
    let lock = NSLock()
    var replies: [UInt8] = []
    var jobs: [PostScriptJob] = []
    var completion: (@Sendable (Bool) -> Void)?
    let ended = DispatchSemaphore(value: 0)

    func service() -> PostScriptPrintService {
        let service = PostScriptPrintService { job, completion in
            self.lock.withLock { self.jobs.append(job); self.completion = completion }
        }
        service.opened(send: { data in self.lock.withLock { self.replies += data } },
                       close: { self.ended.signal() })
        return service
    }
    func acknowledge(_ accepted: Bool) { lock.withLock { completion }?(accepted) }
    var bytes: [UInt8] { lock.withLock { replies } }
    var submitted: [PostScriptJob] { lock.withLock { jobs } }
}

private let printPS = Data("%!PS-Adobe-3.0\n0 0 1 setrgbcolor\n72 72 36 36 rectfill\nshowpage\n".utf8)
private let printControl = Data("Hnext\nPme\nJColor test\nofA001next\nUfA001next\nNcolor.ps\n".utf8)

private func printFile(_ code: UInt8, _ name: String, _ data: Data, terminator: UInt8 = 0) -> Data {
    Data([code]) + Data("\(data.count) \(name)\n".utf8) + data + Data([terminator])
}

private func printTransfer(controlFirst: Bool = false, control: Data = printControl, document: Data = printPS) -> Data {
    let c = printFile(2, "cfA001next", control)
    let d = printFile(3, "fA001next", document)
    return Data([2]) + Data("lp\n".utf8) + (controlFirst ? c + d : d + c)
}

@Suite(.serialized) struct PostScriptPrintingTests {
    @Test(arguments: [false, true]) func fragmentedAndCoalescedJobs(controlFirst: Bool) {
        for fragmented in [false, true] {
            let probe = PrintProbe()
            let receiver = probe.service()
            let transfer = printTransfer(controlFirst: controlFirst)
            if fragmented { for byte in transfer { receiver.received(Data([byte])) } }
            else { receiver.received(transfer) }
            #expect(probe.bytes == [0, 0, 0, 0])
            #expect(probe.submitted.count == 1)
            #expect(probe.submitted.first?.data == printPS)
            #expect(probe.submitted.first?.title == "Color test")
            #expect(probe.submitted.first?.copies == 1)
            probe.acknowledge(true)
            #expect(probe.ended.wait(timeout: .now() + 2) == .success)
            #expect(probe.bytes == [0, 0, 0, 0, 0])
            receiver.received(transfer)
            #expect(probe.submitted.count == 1)
            receiver.closed()
        }
    }

    @Test func submissionFailureRejectsFinalFile() {
        let probe = PrintProbe(), receiver = probe.service()
        receiver.received(printTransfer())
        probe.acknowledge(false)
        #expect(probe.ended.wait(timeout: .now() + 2) == .success)
        #expect(probe.bytes == [0, 0, 0, 0, 1])
        receiver.closed()
    }

    @Test func truncatedJobsNeverSubmit() {
        let transfer = printTransfer()
        for count in 0..<transfer.count {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(Data(transfer.prefix(count)))
            receiver.closed()
            #expect(probe.submitted.isEmpty)
        }
    }

    @Test func rejectsBadCommandsSizesAndPaths() {
        let headers = ["\u{3}0 f\n", "\u{3}-1 f\n", "\u{3}33554433 f\n",
                       "\u{2}65537 c\n", "\u{3}999999999999999999999999 f\n",
                       "\u{3}2 ../bad\n", "\u{3}2 /tmp/bad\n", "\u{3}2 f extra\n",
                       "\u{4}2 f\n", String(repeating: "a", count: 1025)]
        for header in headers {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(Data("\u{2}lp\n".utf8))
            receiver.received(Data(header.utf8))
            #expect(probe.bytes.last == 1)
            #expect(probe.submitted.isEmpty)
            receiver.closed()
        }
        for command in ["\u{2}other\n", "\u{5}lp me\n", "\u{2}lp extra\n"] {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(Data(command.utf8))
            #expect(probe.bytes == [1])
            receiver.closed()
        }
    }

    @Test func rejectsInvalidContentsAndReferences() {
        let badControls = ["Hnext\nPme\nofMissing\n", "Hnext\nPme\nffA001next\n".replacingOccurrences(of: "ff", with: "pf"),
                           "Hnext\nPme\n", "Pme\nofA001next\n", "Hnext\nPme\nofA001next",
                           "Hnext\nPme\nJbad\u{0}\nofA001next\n",
                           "Hnext\nPme\n" + String(repeating: "ofA001next\n", count: 100)]
        for control in badControls {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(printTransfer(control: Data(control.utf8)))
            #expect(probe.bytes.last == 1)
            #expect(probe.submitted.isEmpty)
            receiver.closed()
        }
        for document in [Data("%PDF-1.0".utf8), Data("text".utf8)] {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(printTransfer(document: document))
            #expect(probe.bytes.last == 1)
            #expect(probe.submitted.isEmpty)
            receiver.closed()
        }
        let probe = PrintProbe(), receiver = probe.service()
        receiver.received(Data("\u{2}lp\n".utf8) + printFile(3, "fA001next", printPS, terminator: 1))
        #expect(probe.bytes.last == 1)
        #expect(probe.submitted.isEmpty)
        receiver.closed()
    }

    @Test func duplicateFilesAndAbort() {
        let probe = PrintProbe(), receiver = probe.service()
        let file = printFile(3, "fA001next", printPS)
        receiver.received(Data("\u{2}lp\n".utf8) + file + file)
        #expect(probe.bytes.last == 1)
        #expect(probe.submitted.isEmpty)
        receiver.closed()
        let other = PrintProbe(), aborted = other.service()
        aborted.received(Data("\u{2}lp\n".utf8) + file + Data([1, 10]))
        aborted.received(printFile(2, "cfA001next", printControl))
        #expect(other.submitted.isEmpty)
        aborted.closed()
    }

    @Test func copiesAndBSDFormats() {
        for format in ["f", "l", "o"] {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(printTransfer(control: Data("Hnext\nPme\n\(format)fA001next\n\(format)fA001next\n".utf8),
                                           document: Data([4]) + printPS))
            #expect(probe.submitted.first?.copies == 2)
            #expect(probe.submitted.first?.data == Data([4]) + printPS)
            probe.acknowledge(true)
            #expect(probe.ended.wait(timeout: .now() + 2) == .success)
            receiver.closed()
        }
    }

    @Test func disconnectDoesNotResubmitOrReply() {
        let probe = PrintProbe(), receiver = probe.service()
        receiver.received(printTransfer())
        receiver.closed()
        probe.acknowledge(true)
        receiver.received(Data()) // Serialize after completion callback.
        #expect(probe.bytes == [0, 0, 0, 0])
        #expect(probe.submitted.count == 1)
    }

    @Test func boundsConcurrentTransfersAndReleasesSlots() {
        var probes: [PrintProbe] = [], receivers: [PostScriptPrintService] = []
        for _ in 0..<5 {
            let probe = PrintProbe(), receiver = probe.service()
            receiver.received(Data("\u{2}lp\n".utf8))
            probes.append(probe); receivers.append(receiver)
        }
        #expect(probes.prefix(4).allSatisfy { $0.bytes == [0] })
        #expect(probes[4].bytes == [1])
        receivers.forEach { $0.closed() }
        let probe = PrintProbe(), receiver = probe.service()
        receiver.received(Data("\u{2}lp\n".utf8))
        #expect(probe.bytes == [0])
        receiver.closed()
    }
    @Test func largeUploadsPreserveFragmentsAndFileBoundaries() {
        let document = printPS + Data((0..<131_072).map { UInt8(truncatingIfNeeded: $0) })
        for controlFirst in [false, true] {
            let transfer = printTransfer(controlFirst: controlFirst, document: document)
            for size in [1, 1460, 65_536] {
                let probe = PrintProbe(), receiver = probe.service()
                var fragments: [Data] = []
                for start in stride(from: 0, to: transfer.count, by: size) {
                    let fragment = transfer[start..<min(start + size, transfer.count)]
                    fragments.append(fragment)
                    receiver.received(fragment)
                }
                #expect(fragments.reduce(into: Data()) { $0.append($1) } == transfer)
                #expect(probe.bytes == [0, 0, 0, 0])
                #expect(probe.submitted.count == 1)
                #expect(probe.submitted.first?.data == document)
                probe.acknowledge(true)
                #expect(probe.ended.wait(timeout: .now() + 2) == .success)
                #expect(probe.bytes == [0, 0, 0, 0, 0])
                receiver.closed()
            }
        }
        let probe = PrintProbe(), receiver = probe.service()
        receiver.received(Data("\u{2}lp\n".utf8) + printFile(3, "fA001next", document))
        receiver.received(Data([1, 10]))
        receiver.received(printFile(2, "cfA001next", printControl) + printFile(3, "fA001next", printPS))
        #expect(probe.submitted.count == 1)
        #expect(probe.submitted.first?.data == printPS)
        receiver.closed()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_LPD_BENCHMARK"] == "1"))
    func fragmentedUploadBenchmark() {
        for size in [65_536, 1_000_000, 4_000_000] {
            let document = printPS + Data(repeating: 0x61, count: size - printPS.count)
            let transfer = printTransfer(document: document)
            for chunk in [1460, 65_536] {
                let fragments = stride(from: 0, to: transfer.count, by: chunk).map {
                    transfer[$0..<min($0 + chunk, transfer.count)]
                }
                var samples: [Double] = []
                for sample in 0..<8 {
                    let probe = PrintProbe(), receiver = probe.service()
                    let start = ProcessInfo.processInfo.systemUptime
                    for fragment in fragments { receiver.received(fragment) }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    #expect(probe.bytes == [0, 0, 0, 0])
                    #expect(probe.submitted.count == 1)
                    #expect(probe.submitted.first?.data == document)
                    receiver.closed()
                    if sample > 0 { samples.append(elapsed) }
                }
                print("LPD bytes=\(size) chunk=\(chunk) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
            }
        }
    }



    @Test func hostArgumentsKeepPSRawAndDoNotInterpretTitle() {
        let job = PostScriptJob(data: printPS, title: "-d other; $(touch /tmp/no)", copies: 2)
        let arguments = HostPostScriptPrinter.arguments(file: URL(fileURLWithPath: "/tmp/private/job.ps"), job: job)
        #expect(arguments == ["-h", "localhost", "-d", "HP_Color_Laser_PS", "-o", "raw", "-o", "job-sheets=none",
                              "-n", "2", "-t", job.title, "--", "/tmp/private/job.ps"])
    }
}

@Test func jetDirectRawSubmitsOnControlDAndOnClose() {
    final class Box: @unchecked Sendable {
        let lock = NSLock(); var jobs: [Data] = []; var replies: [UInt8] = []
    }
    let box = Box()
    let submit: PostScriptPrintService.Submit = { job, done in box.lock.withLock { box.jobs.append(job.data) }; done(true) }
    let service = RawPostScriptPrintService(submit: submit)
    service.opened(send: { d in box.lock.withLock { box.replies += d } }, close: {})
    service.received(Data([4]) + printPS.prefix(10))
    service.received(printPS.dropFirst(10) + Data([4]))
    #expect(box.jobs == [printPS])
    #expect(box.replies == [4])
    service.received(printPS)
    service.closed()
    #expect(box.jobs == [printPS, printPS])
    let other = RawPostScriptPrintService(submit: submit)
    other.opened(send: { _ in }, close: {})
    other.received(Data("not postscript".utf8))
    other.closed()
    #expect(box.jobs.count == 2)
}
