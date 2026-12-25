import AppKit
import Testing
@testable import GuestBrowserHost

/// A glass of 1120 x 832 guest pixels at two points each, with a margin of 10 at the left.
private final class Glass: NSView, PageGlass {
    var guestScreenRect = NSRect(x: 10, y: 0, width: 2240, height: 1664)
    var isDeep = false
    func shows(width: Int, height: Int, deep: Bool) -> Bool { width == 1120 && height == 832 && deep == isDeep }
    func pagesMoved() {}
    var dragsOutsidePages = false
}

private func word(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
private func place(x: Int, y: Int, deep: Bool = false, _ covers: [[Int]] = []) -> PagePlace? {
    PagePlace([76, 1, deep ? 1 : 0] + word(1120) + word(832) + word(x) + word(y) + [UInt8(covers.count)] + covers.flatMap { $0.flatMap(word) })
}

@Test func placeOfAPageIsRead() throws {
    #expect(PagePlace([76] + [UInt8](repeating: 0, count: 11)) == nil)
    let read = try #require(place(x: -20, y: 72, [[-1, 5, 30, 40]]))
    #expect(read.screen == (1120, 832) && !read.deep && read.origin == CGPoint(x: -20, y: 72))
    #expect(read.covers == [CGRect(x: -1, y: 5, width: 30, height: 40)])
}

@Test func partsWithoutCoversAreTheRestOfThePage() {
    let page = CGRect(x: 0, y: 0, width: 100, height: 80)
    let covers = [CGRect(x: 10, y: 10, width: 20, height: 20), CGRect(x: 20, y: 20, width: 90, height: 10), CGRect(x: 200, y: 0, width: 5, height: 5)]
    let parts = PagePlace.parts(of: page, without: covers)
    for y in 0..<80 {
        for x in 0..<100 {
            let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            #expect(parts.filter { $0.contains(point) }.count == (covers.contains { $0.contains(point) } ? 0 : 1))
        }
    }
    #expect(PagePlace.parts(of: page, without: [page]).isEmpty)
}

@MainActor @Test func pageGoesIntoTheGlassAndBack() throws {
    guard !NSScreen.screens.isEmpty else { return }
    let window = UnseenWindow(width: 2260, height: 1664)
    let glass = Glass(frame: NSRect(x: 0, y: 0, width: 2260, height: 1664))
    window.contentView = glass
    let page = WebPage(width: 400, height: 300)
    defer { page.close() }
    page.show(at: try #require(place(x: 100, y: 50, [[0, 0, 100, 300]])), in: glass)
    let pane = try #require(page.pane)
    #expect(pane.superview === glass && page.view.window === window)
    #expect(pane.frame == NSRect(x: 210, y: 1664 - 100 - 600, width: 800, height: 600))
    #expect(page.view.frame == pane.bounds && page.view.pageZoom == 2)
    #expect(!pane.isSeen(at: NSPoint(x: 300, y: 1200)) && pane.isSeen(at: NSPoint(x: 420, y: 1200)))

    // The other screen is shown: the page is not on it.
    glass.isDeep = true
    pane.arrange()
    #expect(!pane.isSeen(at: NSPoint(x: 420, y: 1200)))
    glass.isDeep = false

    // Partly off the screen's edge, and of another size.
    page.show(at: place(x: 920, y: 50), in: glass)
    #expect(page.pane === pane && pane.inSight == [CGRect(x: 0, y: 0, width: 200, height: 300)])
    page.resize(width: 200, height: 100)
    #expect(pane.frame.size == NSSize(width: 400, height: 200) && pane.inSight == [CGRect(x: 0, y: 0, width: 200, height: 100)])

    page.show(at: nil, in: glass)
    #expect(page.pane == nil && glass.subviews.isEmpty && page.view.window === page.window)
    #expect(page.view.pageZoom == 1 && page.view.frame.size == NSSize(width: 200, height: 100))
}

/// The guest draws the page from pictures, with NeXT's fonts or less smoothing: the wheel is still the page's, which is in
/// its own window, a point to each guest pixel.
@MainActor @Test func theWheelGoesToAPageTheGuestDraws() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    try await inGlass { glass, _ in
        let page = WebPage(width: 400, height: 300)
        defer { page.close() }
        page.view.loadHTMLString("<body style='margin:0'><div id=box style='position:absolute;left:200px;top:0;width:200px;height:300px;overflow-y:scroll'><p style='height:2000px'></div><p style='height:3000px'>", baseURL: nil)
        // The page is there, and has been drawn: a wheel turned before that is lost.
        for _ in 0..<500 {
            if (try? await page.view.evaluateJavaScript("document.readyState == 'complete' && !!document.getElementById('box')")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await page.view.callAsyncJavaScript("await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))); return true", contentWorld: .page)
        _ = try await page.view.takeSnapshot(configuration: nil)
        page.show(at: nil, drawn: try #require(place(x: 100, y: 50, [[0, 0, 100, 300]])), in: glass)
        let pane = try #require(page.wheelPane)
        #expect(page.pane == nil && pane.superview === glass && page.view.window === page.window && page.view.pageZoom == 1)
        #expect(pane.frame == NSRect(x: 210, y: 1664 - 100 - 600, width: 800, height: 600))
        // Nothing of the Mac's is seen there, so the pointer and the keys stay the guest's.
        #expect(!pane.isSeen(at: NSPoint(x: 420, y: 1200)) && pane.isThere(at: NSPoint(x: 420, y: 1200)) && !pane.isThere(at: NSPoint(x: 300, y: 1200)) && !pane.hasKeys)

        /// Two fingers at a place in the page, so many of the Mac's points up.
        func turn(_ points: Int32, x: Double, y: Double) throws {
            // An event without a window says where it is on the Mac's screen; the pane takes that for a place in its window.
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -points, wheel2: 0, wheel3: 0))
            wheel.location = CGPoint(x: pane.frame.minX + x * 2, y: (NSScreen.screens.first?.frame.maxY ?? 0) - (pane.frame.maxY - y * 2))
            pane.scroll(try #require(NSEvent(cgEvent: wheel)))
        }
        @MainActor func tops() async throws -> [Int] {
            let result = try await page.view.evaluateJavaScript("[scrollY, document.getElementById('box').scrollTop]")
            return try #require(result as? [Int])
        }
        /// Where they are once they have come to `expected`, or after five seconds.
        @MainActor func tops(_ expected: [Int]) async throws -> [Int] {
            for _ in 0..<250 where try await tops() != expected { try await Task.sleep(for: .milliseconds(20)) }
            return try await tops()
        }
        // Two points of the Mac's are a pixel of the guest's here. Odd ones are not lost.
        try turn(121, x: 150, y: 100)
        try turn(119, x: 150, y: 100)
        #expect(try await tops([120, 0]) == [120, 0])
        #expect(pane.lastScroll > 0)
        // What scrolls under the pointer.
        try turn(80, x: 300, y: 100)
        #expect(try await tops([120, 40]) == [120, 40])
        try turn(-400, x: 150, y: 100)
        #expect(try await tops([0, 40]) == [0, 40])

        // As on the Mac again: the page itself, and the pane for the wheel alone is gone.
        page.show(at: place(x: 100, y: 50), in: glass)
        #expect(page.wheelPane == nil && page.pane?.showsPage == true && glass.subviews.count == 1)
        page.show(at: nil, drawn: place(x: 100, y: 50), in: glass)
        #expect(page.pane == nil && page.wheelPane != nil && glass.subviews.count == 1 && page.view.window === page.window)
        page.show(at: nil, in: glass)
        #expect(page.wheelPane == nil && glass.subviews.isEmpty)
    }
}

@MainActor private func inGlass(_ body: (Glass, NSWindow) async throws -> Void) async rethrows {
    let window = UnseenWindow(width: 2260, height: 1664)
    let glass = Glass(frame: NSRect(x: 0, y: 0, width: 2260, height: 1664))
    window.contentView = glass
    try await body(glass, window)
}

/// NeXTSTEP moves its window by itself; the page would come along late.
@MainActor @Test func aPageGivesWayWhileItsWindowIsDragged() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    try await inGlass { glass, _ in
        let page = WebPage(width: 400, height: 300)
        defer { page.close() }
        page.show(at: try #require(place(x: 100, y: 80)), in: glass)
        let pane = try #require(page.pane), whole = [CGRect(x: 0, y: 0, width: 400, height: 300)]
        // From elsewhere on the screen, and from below: no matter to the page.
        pane.dragged(from: NSPoint(x: 100, y: pane.frame.maxY + 40))
        pane.dragged(from: NSPoint(x: 500, y: pane.frame.minY - 10))
        pane.dragged(from: NSPoint(x: 500, y: pane.frame.maxY + 130))
        #expect(pane.inSight == whole)
        // By the title: at once, and until it is let go of and rests.
        glass.dragsOutsidePages = true
        pane.dragged(from: NSPoint(x: 500, y: pane.frame.maxY + 80))
        #expect(pane.inSight.isEmpty && page.view.window === glass.window)
        page.show(at: place(x: 120, y: 90), in: glass)
        try await Task.sleep(for: .milliseconds(300))
        #expect(pane.inSight.isEmpty)
        glass.dragsOutsidePages = false
        pane.land()
        page.show(at: place(x: 130, y: 95), in: glass)
        #expect(pane.inSight.isEmpty)
        try await Task.sleep(for: .milliseconds(400))
        #expect(pane.inSight == whole && pane.frame.minX == 270)
        // A window that moves with a button held, however it was taken hold of.
        glass.dragsOutsidePages = true
        page.show(at: place(x: 140, y: 95), in: glass)
        #expect(pane.inSight.isEmpty)
        glass.dragsOutsidePages = false
        // One that moves by itself is followed.
        pane.land()
        try await Task.sleep(for: .milliseconds(400))
        page.show(at: place(x: 150, y: 95), in: glass)
        #expect(pane.inSight == whole)
    }
}

/// What is chosen in the guest's menus is seen: the page itself looks as on the Mac, so all else is pictures. Colors asked
/// for by an older WebBrowser change nothing: the page stays in the glass, where it scrolls fast.
@MainActor @Test func thePageItselfIsShownOnlyIfItLooksAsChosen() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    try await inGlass { glass, _ in
        for deep in [false, true] {
            glass.isDeep = deep
            let service = WebBrowserService(home: "about:blank", glass: { glass })
            service.opened(send: { _ in }, close: {})
            defer { service.closed() }
            /// Says a message, and whether the page is in the glass then.
            @MainActor func check(_ letter: String, _ bytes: [UInt8], _ isShown: Bool) async throws {
                service.received(Data(Array(letter.utf8) + bytes))
                try await Task.sleep(for: .milliseconds(60))
                let panes = glass.subviews.compactMap { $0 as? PagePane }, shown = panes.contains(where: \.showsPage)
                #expect(shown == isShown, "\(letter) \(bytes), deep: \(deep)")
                // Drawn by the guest where it says the page is, it still has the wheel there.
                #expect(panes.count == (letter == "H" ? 0 : 1), "\(letter) \(bytes), deep: \(deep)")
            }
            try await check("H", [1, 144, 1, 44, 12], false)
            try await check("L", [1, deep ? 1 : 0] + word(1120) + word(832) + word(100) + word(50) + [0], true)
            for (letter, value, isShown) in [("T", 50, false), ("T", 100, true), ("N", 1, false), ("N", 0, true), ("D", 8, true), ("D", 12, true), ("D", 16, true), ("D", 24, true)] as [(String, UInt8, Bool)] {
                try await check(letter, [value], isShown)
            }
            service.closed()
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Black text on white: NeXT's fonts have no other pixels in the guest's picture, whatever screen the Mac has.
@MainActor @Test func nextFontsAreNotSmoothed() async throws {
    let page = WebPage(width: 500, height: 200)
    defer { page.close() }
    page.view.loadHTMLString("<body style='background:white;color:black'><p style='font:16px Verdana'>Quick brown fox jumps over the lazy dog</p><p style='font:16px Georgia'>Quick brown fox jumps over the lazy dog</p>", baseURL: nil)
    /// Black pixels, and those between black and white.
    func text() async throws -> (black: Int, gray: Int) {
        try await Task.sleep(for: .milliseconds(700))
        let taken: CGImage? = await withCheckedContinuation { answer in page.snapshot { answer.resume(returning: $0) } }
        let image = try #require(taken)
        let pixels = try #require(WebPage.pixels(of: image, width: 500, height: 200))
        let reds = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
        return (reds.filter { $0 < 20 }.count, reds.filter { $0 >= 20 && $0 < 235 }.count)
    }
    for _ in 0..<20 where try await text().black == 0 {}
    let mac = try await text()
    page.setNextFonts(true)
    let next = try await text()
    page.setNextFonts(false)
    let again = try await text()
    print("text: Mac \(mac), NeXT \(next)")
    #expect(mac.gray > 500 && next.black > 500 && next.gray == 0 && again == mac)
}
