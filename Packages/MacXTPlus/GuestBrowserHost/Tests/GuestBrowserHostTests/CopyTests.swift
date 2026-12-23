import AppKit
import os
import Testing
@testable import GuestBrowserHost

@Test func copiedTextIsInTheGuestsEncoding() {
    #expect(WebPage.pasteboardBytes("a\r\nb\rc\0d") == Array("a\nb\ncd".utf8))
    #expect(WebPage.pasteboardBytes("e\u{301}\u{201C}") == [0xDD, 0xAA])
    #expect(!WebPage.pasteboardBytes("中").contains(0))
}

/// What the ways a page has of copying bring the guest. WebKit writes to the Mac's clipboard too, which is
/// put back as it was.
@MainActor @Test func whatAPageCopiesGoesToTheGuest() async throws {
    let board = NSPasteboard.general
    let kept = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    defer {
        board.clearContents()
        board.writeObjects(kept.map { pairs in let item = NSPasteboardItem(); pairs.forEach { item.setData($1, forType: $0) }; return item })
    }
    // A button on each row of 40 pixels.
    let rows = ["navigator.clipboard.writeText('api')",
                "navigator.clipboard.write([new ClipboardItem({'text/plain': new Blob(['item'], {type: 'text/plain'})})])",
                "const t = document.createElement('textarea'); t.value = 'command\\nx'; document.body.append(t); t.select(); document.execCommand('copy'); t.remove()",
                "const s = document.createElement('span'); s.textContent = 'own'; document.body.append(s); s.addEventListener('copy', e => { e.stopPropagation(); e.preventDefault(); e.clipboardData.setData('text/plain', 'given'); }); getSelection().selectAllChildren(s); document.execCommand('copy'); s.remove()",
                "getSelection().selectAllChildren(document.getElementById('p'))"]
    let html = "<body style='margin:0'>" + rows.enumerated().map { "<button style='position:absolute;left:0;top:\($0 * 40)px;width:200px;height:40px' onclick=\"\($1)\">b</button>" }.joined()
        + "<p id=p style='position:absolute;top:240px'>selected</p>"
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString).html")
    try Data(html.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }

    let sent = OSAllocatedUnfairLock<[UInt8]>(initialState: [])
    let service = WebBrowserService(home: file.absoluteString)
    service.opened(send: { data in if data.first == UInt8(ascii: "k") { sent.withLock { $0 = Array(data) } } }, close: {})
    defer { service.closed() }
    func say(_ letter: String, _ bytes: [UInt8] = []) { service.received(Data(Array(letter.utf8) + bytes)) }
    func copied(_ act: () -> Void) async throws -> String? {
        sent.withLock { $0 = [] }
        act()
        for _ in 0..<40 where sent.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(25)) }
        let message = sent.withLock { $0 }
        guard message.count > 5 else { return nil }
        #expect(message[1..<5].reduce(0) { $0 << 8 | Int($1) } == message.count - 5)
        return String(decoding: message[5...], as: UTF8.self)
    }
    func click(_ row: Int) { for kind: UInt8 in [1, 2] { say("M", [kind, 0, 50, 0, UInt8(row * 40 + 20), 1]) } }
    say("H", [1, 144, 1, 44, 12])
    try await Task.sleep(for: .seconds(2))
    // A WebBrowser that does not know the message is not sent it.
    let old = try await copied { click(0) }
    #expect(old == nil)
    say("C")
    var texts: [String?] = []
    for row in 0..<4 { texts.append(try await copied { click(row) }) }
    #expect(texts == ["api", "item", "command\nx", "given"])
    // The guest's Copy: what is selected.
    let none = try await copied { click(4) }
    let selected = try await copied { say("K", [1, 0, 0, 0x63, 0, 8]) }
    #expect(none == nil && selected == "selected")
}
