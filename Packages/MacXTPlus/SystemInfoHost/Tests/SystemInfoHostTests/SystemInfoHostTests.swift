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
