import AppKit
import Testing
import UserModeNetwork
import WebKit
@testable import GuestBrowserHost
@testable import MacXTCore

private let environment = ProcessInfo.processInfo.environment

/// The wheel over the guest's WebBrowser, with the page itself in the glass and with NeXTSTEP drawing it. Opt-in, and
/// nothing is seen of it on the Mac: MACXT_WEBSCROLL_HD is a disk image (it is cloned) as SharedClipboardGuestTests has
/// it, with into and jobs.sh in the home folder of "me"; MACXT_WEBSCROLL_ROM the ROM; MACXT_WEBSCROLL_APP the guest's
/// WebBrowser, the program itself; MACXT_WEBSCROLL_OPTIONS the machine ("--turbo --color").
@MainActor @Test(.enabled(if: environment["MACXT_WEBSCROLL_HD"] != nil), .timeLimit(.minutes(6)))
func theWheelScrollsThePageHoweverItIsShown() async throws {
    let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("webscroll-\(UUID().uuidString)")
    let folder = work.appendingPathComponent("folder"), disk = work.appendingPathComponent("hd.img")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: work) }
    try files.copyItem(at: URL(fileURLWithPath: environment["MACXT_WEBSCROLL_HD"]!), to: disk)
    try files.copyItem(at: URL(fileURLWithPath: try #require(environment["MACXT_WEBSCROLL_APP"])), to: folder.appendingPathComponent("WebBrowser"))
    let port: UInt16 = 18_025
    let options = (environment["MACXT_WEBSCROLL_OPTIONS"] ?? "--turbo --color").split(separator: " ").map(String.init)
    let session = EmulatorSession(arguments: ["MacXT", "--rom", try #require(environment["MACXT_WEBSCROLL_ROM"]), "--hd", disk.path, "--no-cd-drive", "--no-sound", "--no-microphone",
                                              "--no-clipboard", "--jit", "--share", folder.path, "--forward-port", "\(port):23"] + options)
    let renderer = try #require(session.renderer), unseen = try #require(UnseenSession(session)), (view, window) = (unseen.view, unseen.window)
    defer { unseen.end() }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    func until(_ seconds: Double, _ isTrue: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 20) { if isTrue() { return true }; await pause(0.05) }
        return isTrue()
    }
    func save(_ name: String) throws {
        guard let folder = environment["MACXT_WEBSCROLL_PICTURES"] else { return }
        let (w, h) = (view.screen.width, view.screen.height), picture = try renderer.renderOffscreen(width: w, height: h)
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: Data(picture) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
    /// A place on the guest's screen, from its top left, in the window.
    func inWindow(_ x: Double, _ y: Double) -> NSPoint {
        let area = view.guestScreenRect, zoom = area.width / Double(view.screen.width)
        return view.convert(NSPoint(x: area.minX + (x + 0.5) * zoom, y: area.maxY - (y + 0.5) * zoom), to: nil)
    }
    func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: inWindow(x, y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click(_ x: Double, _ y: Double) async {
        view.mouseMoved(with: mouse(.mouseMoved, x, y))
        await pause(0.5)
        view.mouseDown(with: mouse(.leftMouseDown, x, y))
        await pause(0.1)
        view.mouseUp(with: mouse(.leftMouseUp, x, y))
        await pause(0.5)
    }
    /// Two fingers on the trackpad at a place on the guest's screen: so many of the Mac's points in each of some frames.
    func twoFingers(_ x: Double, _ y: Double, by points: Int32, frames: Int) async throws {
        view.mouseMoved(with: mouse(.mouseMoved, x, y))
        await pause(0.5)
        // An event without a window says where it is on the Mac's screen; the view takes that for a place in its window.
        let place = inWindow(x, y), top = NSScreen.screens.first?.frame.maxY ?? 0
        for _ in 0..<frames {
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0))
            wheel.location = CGPoint(x: place.x, y: top - place.y)
            view.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
            await pause(0.016)
        }
        await pause(2)
    }
    func command(_ character: Character, _ keyCode: UInt16) async {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let key = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                       characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: keyCode)!
            if kind == .keyDown { view.keyDown(with: key) } else { view.keyUp(with: key) }
            await pause(0.06)
        }
        view.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
    }
    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    var jobs = 0
    func guest(_ commands: String) async throws -> String {
        jobs += 1
        try Data((commands + "\n").utf8).write(to: file("job.new"))
        try files.moveItem(at: file("job.new"), to: file("job\(jobs)"))
        let isDone = await until(60) { (try? Data(contentsOf: file("done\(jobs)")))?.isEmpty == false }
        try #require(isDone)
        return (try? String(contentsOf: file("out\(jobs)"), encoding: .isoLatin1)) ?? ""
    }
    /// The page itself in the glass, and where the glass only takes the wheel for a page the guest draws.
    func pane() -> PagePane? { view.subviews.compactMap { $0 as? PagePane }.first(where: \.showsPage) }
    func wheelPane() -> PagePane? { view.subviews.compactMap { $0 as? PagePane }.first { !$0.showsPage } }
    /// The scroller's knob in the guest's picture, beside the page at `y`.
    func knob(_ x: Double, _ y: Double) throws -> Range<Int> {
        let picture = try #require(renderer.picture)
        return try #require(NeXTScroller.find(.vertical, at: Int(x), Int(y), in: picture)).knob
    }

    await pause(Double(environment["MACXT_WEBSCROLL_BOOT"] ?? "60")!)
    try save("desktop")
    var line = try TelnetLine(port: port, runs: "./into `ps -axc | awk '/Workspace/ {print $1}'` sh jobs.sh")
    if !(await until(60) { files.fileExists(atPath: file("up").path) }) {       // telnet was not there yet
        line.hangUp()
        line = try TelnetLine(port: port, runs: "./into `ps -axc | awk '/Workspace/ {print $1}'` sh jobs.sh")
    }
    try #require(await until(60) { files.fileExists(atPath: file("up").path) })
    defer { line.hangUp() }
    print("WEBSCROLL start", try await guest("cp WebBrowser /tmp/WebBrowser && chmod 755 /tmp/WebBrowser && (/tmp/WebBrowser > /dev/null 2>&1 &); echo started"))
    try #require(await until(40) { pane() != nil })
    let web = pane()!.web
    web.loadHTMLString("<title>tall</title><body style='margin:20px;font:14px Helvetica'>" + (0..<300).map { "<p>Line \($0) the quick brown fox jumps over the lazy dog</p>" }.joined(), baseURL: nil)
    await pause(4)
    try save("live")
    func top() async throws -> Double { try #require(try await web.evaluateJavaScript("scrollY") as? Double) }
    func place() -> CGRect {
        let pane = pane()!, area = view.guestScreenRect, zoom = pane.zoom
        return CGRect(x: (pane.frame.minX - area.minX) / zoom, y: (area.maxY - pane.frame.maxY) / zoom, width: pane.frame.width / zoom, height: pane.frame.height / zoom)
    }
    await click(Double(place().maxX) - 60, Double(place().minY) - 42)      // the window's title: in front of all, and the keys are WebBrowser's
    await pause(2)
    let page = place(), middle = (x: Double(page.midX), y: Double(page.midY))
    print("WEBSCROLL page", page, pane()!.inSight)

    // The page itself: the wheel is its own.
    try await twoFingers(middle.x, middle.y, by: -10, frames: 20)
    let live = try await top()
    print("WEBSCROLL live", live)
    #expect(live == 200)
    _ = try await web.evaluateJavaScript("scrollTo(0, 0); true")

    // With NeXT's fonts NeXTSTEP draws the page from pictures. The wheel is still the page's own, to the pixel.
    let fonts = (environment["MACXT_WEBSCROLL_FONTS"] ?? "30,72,145,32,145,52").split(separator: ",").compactMap { Double($0) }
    await click(fonts[0], fonts[1])
    await pause(1)
    try save("fonts")
    await click(fonts[2], fonts[3])
    #expect(await until(5) { pane() == nil && wheelPane() != nil })
    await pause(4)
    try save("next-fonts")
    let atTop = try knob(middle.x, middle.y)
    try await twoFingers(middle.x, middle.y, by: -10, frames: 20)
    try save("next-fonts-scrolled")
    let drawn = try await top()
    print("WEBSCROLL drawn with NeXT fonts", drawn, atTop, try knob(middle.x, middle.y))
    #expect(drawn == 200)
    #expect(try knob(middle.x, middle.y).lowerBound > atTop.lowerBound)
    try await twoFingers(middle.x, middle.y, by: 100, frames: 10)
    #expect(try await top() == 0)
    await click(fonts[4], fonts[5])      // the Fonts menu is still there
    #expect(await until(5) { pane() != nil && wheelPane() == nil })

    // Live Page off: NeXTSTEP draws it and the Mac is not told where. The wheel works the scroller beside it, as in any
    // window of NeXTSTEP's, a knob's step at a time.
    await command("l", 37)
    try #require(await until(5) { pane() == nil && wheelPane() == nil })
    await pause(4)
    try save("pictures")
    try await twoFingers(middle.x, middle.y, by: -10, frames: 20)
    try save("scrolled")
    let byHand = try await top()
    print("WEBSCROLL by the scroller", byHand)
    #expect(byHand > 100 && byHand < 400)
    try await twoFingers(middle.x, middle.y, by: 100, frames: 10)
    let back = try await top()
    print("WEBSCROLL back", back)
    #expect(back == 0)
}
