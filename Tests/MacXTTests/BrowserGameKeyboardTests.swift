import AppKit
import Testing
import WebKit
@testable import GuestBrowserHost

@MainActor @Test func browserGameReceivesHeldKeysAndPhysicalCodes() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let page = WebPage(width: 640, height: 480)
    defer { page.close() }
    page.view.loadHTMLString("""
        <body style="height:3000px"><canvas tabindex="0" id="game"></canvas>
        <script>
        window.received = [];
        for (const type of ['keydown', 'keyup']) document.addEventListener(type, event => {
            event.preventDefault();
            received.push([event.type, event.key, event.code, event.keyCode, event.isTrusted]);
        });
        document.getElementById('game').focus();
        </script>
        """, baseURL: nil)
    func waitForCount(_ count: Int) async throws {
        for _ in 0..<100 {
            if (try? await page.view.evaluateJavaScript("window.received && received.length")) as? Int == count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try await page.view.evaluateJavaScript("window.received && received.length") as? Int == count)
    }
    try await waitForCount(0)
    page.key(down: true, set: 1, character: 0xAD, flags: 0)
    try await waitForCount(1)
    page.key(down: true, set: 0, character: 120, flags: 0)
    try await waitForCount(2)
    page.key(down: false, set: 0, character: 120, flags: 0)
    page.key(down: false, set: 1, character: 0xAD, flags: 0)
    try await waitForCount(4)
    #expect(try await page.view.evaluateJavaScript("JSON.stringify(received)") as? String ==
        "[[\"keydown\",\"ArrowUp\",\"ArrowUp\",38,true],[\"keydown\",\"x\",\"KeyX\",88,true],[\"keyup\",\"x\",\"KeyX\",88,true],[\"keyup\",\"ArrowUp\",\"ArrowUp\",38,true]]")
    #expect(try await page.view.evaluateJavaScript("window.scrollY") as? Int == 0)
}
