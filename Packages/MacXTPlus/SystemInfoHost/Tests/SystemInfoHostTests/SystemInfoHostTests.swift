import Foundation
import Testing
@testable import SystemInfoHost

@Test func reportServiceSendsTheTextOnceAndCloses() {
    final class Received: @unchecked Sendable {
        var data = Data()
        var closed = false
    }
    let received = Received()
    let text = "MacXT System Info\nCPU: Motorola 68040\n"
    SystemInfoService(text: text).opened(send: { received.data.append($0) }, close: { received.closed = true })
    #expect(String(decoding: received.data, as: UTF8.self) == text)
    #expect(received.closed)
    #expect(SystemInfoService.port == 3334 && SystemInfoClipboardService.port == 3335)
}

@Test func clipboardServiceRejectsAnUnknownCommand() {
    final class Received: @unchecked Sendable {
        var data = Data()
        var closed = false
    }
    let received = Received()
    let service = SystemInfoClipboardService(text: "MacXT System Info\n") { _ in true }
    service.opened(send: { received.data.append($0) }, close: { received.closed = true })
    service.received(Data("NOPE\n".utf8))
    #expect(received.data.isEmpty)
    #expect(received.closed)
}

@Test func clipboardParserAcceptsTheThreeRequests() {
    var time = ClipboardRequest.Parser()
    #expect(time.feed(Data("TIME\n".utf8)) == .complete(.time))
    var host = ClipboardRequest.Parser()
    #expect(host.feed(Data("COPY\n".utf8)) == .complete(.copyHostReport))
    let report = "MacXT System Info\nCPU: 68040\n"
    var guest = ClipboardRequest.Parser()
    #expect(guest.feed(Data("COPY \(report.utf8.count)\n\(report)".utf8)) == .complete(.copyGuestReport(report)))
}

@Test func clipboardParserAssemblesPieces() {
    let report = "MacXT System Info\nRAM: 64 MB\n"
    var parser = ClipboardRequest.Parser()
    for byte in Array("COPY \(report.utf8.count)\n\(report)".utf8).dropLast() {
        #expect(parser.feed(Data([byte])) == .incomplete)
    }
    #expect(parser.feed(Data("\n".utf8)) == .complete(.copyGuestReport(report)))
}

@Test func clipboardParserRejectsBadInput() {
    let cases = ["NOPE\n", "TIME\nextra", "COPY 0\n", "COPY 8193\n", "COPY -1\n", "COPY 5\nhello",
                 "COPY 3\nab\u{0}", String(repeating: "A", count: 16)]
    for input in cases {
        var parser = ClipboardRequest.Parser()
        #expect(parser.feed(Data(input.utf8)) == .rejected, "\(input)")
        #expect(parser.feed(Data("TIME\n".utf8)) == .rejected)    // stays rejected
    }
    var long = ClipboardRequest.Parser()
    _ = long.feed(Data("COPY 20\n".utf8))
    #expect(long.feed(Data(repeating: 65, count: 21)) == .rejected)
}
