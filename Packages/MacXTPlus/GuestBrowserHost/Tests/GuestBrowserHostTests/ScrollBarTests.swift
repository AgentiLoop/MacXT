import AppKit
import Testing
@testable import GuestBrowserHost

/// The guest has a scroller of its own for the page, or for the box that scrolls in its place: the Mac's
/// is not seen there. Other boxes keep theirs.
@MainActor @Test func theMacsScrollBarIsHiddenWhereTheGuestHasOne() async throws {
    // As with a mouse: bars that are always there and take room.
    let defaults = UserDefaults.standard, kept = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(kept.merging(["AppleShowScrollBars": "Always"]) { $1 }, forName: UserDefaults.argumentDomain)
    defer { defaults.setVolatileDomain(kept, forName: UserDefaults.argumentDomain) }
    let page = WebPage(width: 400, height: 300)
    defer { page.close() }
    /// The room the bars take from the page, `#main` and `#side`.
    func bars(_ html: String) async throws -> [Int] {
        page.view.loadHTMLString("<!doctype html><meta http-equiv='Content-Security-Policy' content=\"style-src 'unsafe-inline'\"><style>body{margin:0}</style>" + html, baseURL: nil)
        try await Task.sleep(for: .milliseconds(700))
        await withCheckedContinuation { done in page.scrollMetrics { _ in done.resume() } }
        let result = try await page.view.evaluateJavaScript("""
            [innerWidth - document.documentElement.clientWidth].concat(['main', 'side'].map(i => { const e = document.getElementById(i); return e ? e.offsetWidth - e.clientWidth : 0; }))
            """)
        return try #require(result as? [Int])
    }
    let side = "<div id=side style='position:absolute;left:0;top:0;width:80px;height:100px;overflow-y:scroll'><p style='height:900px'></div>"
    let long = try await bars(side + "<p style='height:3000px'>")
    print("bars of a long page", long)
    #expect(long[0] == 0 && long[2] > 0)
    let boxed = try await bars("<div id=main style='position:absolute;left:100px;width:300px;height:300px;overflow-y:auto'><p style='height:3000px'></div>" + side)
    print("bars of a page in a box", boxed)
    #expect(boxed[0] == 0 && boxed[1] == 0 && boxed[2] > 0)
    // It still scrolls, and says where it is.
    page.scroll(kind: 0, value: 2)
    try await Task.sleep(for: .milliseconds(200))
    let top = await withCheckedContinuation { done in page.scrollMetrics { done.resume(returning: $0?.top) } }
    #expect(top == 80)
}
