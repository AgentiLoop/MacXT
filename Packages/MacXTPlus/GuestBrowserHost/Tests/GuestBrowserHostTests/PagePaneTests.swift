import AppKit
import Testing
@testable import GuestBrowserHost

/// A glass of 1120 x 832 guest pixels at two points each, with a margin of 10 at the left.
private final class Glass: NSView, PageGlass {
    var guestScreenRect = NSRect(x: 10, y: 0, width: 2240, height: 1664)
    var isDeep = false
    func shows(width: Int, height: Int, deep: Bool) -> Bool { width == 1120 && height == 832 && deep == isDeep }
    func pagesMoved() {}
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
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 2260, height: 1664), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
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
