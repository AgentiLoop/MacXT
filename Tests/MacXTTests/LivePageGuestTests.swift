import AppKit
import MetalKit
import Testing
import WebKit
@testable import GuestBrowserHost
@testable import MacXTCore

/// The guest's WebBrowser in a running NeXTSTEP, and the page itself above the guest's
/// picture. Needs a hard disk image with the application in the home folder of the user who is
/// logged in by itself (it is copied, not written), a ROM, and a Mac with a display:
/// The application's icon in the File Viewer is at MACXT_LIVE_ICON (x,y).
///     MACXT_LIVE_HD=... MACXT_LIVE_ROM=... swift test -c release -Xswiftc -enable-testing --filter pageIsLiveInTheGuest
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_LIVE_HD"] != nil))
func pageIsLiveInTheGuest() async throws {
    let environment = ProcessInfo.processInfo.environment
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(environment["MACXT_LIVE_HD"])), to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let options = (environment["MACXT_LIVE_OPTIONS"] ?? "--turbo --color").split(separator: " ").map(String.init)
    let session = EmulatorSession(arguments: ["MacXT", "--rom", try #require(environment["MACXT_LIVE_ROM"]), "--hd", disk.path, "--no-sound", "--jit"] + options)
    let renderer = try #require(session.renderer)
    let size = session.screenSizeChoice
    let window = OffScreenWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = GuestView(frame: .zero, device: renderer.device)
    view.delegate = renderer
    renderer.onPictureAvailabilityChange = { [weak view] in view?.hasGuestPicture = $0 }
    view.colorPixelFormat = .bgra8Unorm
    session.attach(view)
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.orderOut(nil); window.contentView = nil }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    func until(_ seconds: Double, _ isTrue: () -> Bool) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !isTrue() { if ProcessInfo.processInfo.systemUptime > end { return false }; await pause(0.05) }
        return true
    }
    /// A place on the guest's screen, from its top left, as an event's.
    func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
        let area = view.guestScreenRect, zoom = area.width / Double(view.screen.width)
        return NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: area.minX + (x + 0.5) * zoom, y: area.maxY - (y + 0.5) * zoom), to: nil), modifierFlags: [], timestamp: 0,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func drag(_ from: (Double, Double), _ to: (Double, Double), steps: Int = 20) async {
        view.mouseMoved(with: event(.mouseMoved, from.0, from.1))
        await pause(0.3)
        view.mouseDown(with: event(.leftMouseDown, from.0, from.1))
        await pause(0.15)
        if from != to {
            for step in 1...steps {
                let part = Double(step) / Double(steps)
                view.mouseDragged(with: event(.leftMouseDragged, from.0 + (to.0 - from.0) * part, from.1 + (to.1 - from.1) * part))
                await pause(0.03)
            }
        }
        view.mouseUp(with: event(.leftMouseUp, to.0, to.1))
        await pause(0.5)
    }
    let codes: [Character: UInt16] = ["k": 40, "l": 37, "o": 31, "a": 0, "c": 8, "v": 9, "\r": 36]
    func type(_ text: String, _ flags: NSEvent.ModifierFlags = []) async {
        for character in text {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let key = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: codes[character]!)!
                if kind == .keyDown { view.keyDown(with: key) } else { view.keyUp(with: key) }
                await pause(0.06)
            }
        }
        view.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
    }
    func save(_ name: String) throws {
        let (w, h) = (view.screen.width, view.screen.height)
        let picture = try renderer.renderOffscreen(width: w, height: h)
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: Data(picture) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        guard let folder = environment["MACXT_LIVE_PICTURES"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
    /// The smallest rectangle around the test page's magenta in the guest's own picture.
    func magenta() throws -> CGRect {
        let w = view.screen.width, picture = try renderer.renderOffscreen(width: w, height: view.screen.height)
        var rows = [Int: Int](), columns = [Int: Int]()
        for i in 0..<picture.count / 4 where picture[i * 4] > 200 && picture[i * 4 + 1] < 60 && picture[i * 4 + 2] > 200 {
            rows[i / w, default: 0] += 1
            columns[i % w, default: 0] += 1
        }
        let y = rows.filter { $0.value > 100 }.keys, x = columns.filter { $0.value > 100 }.keys     // not an icon's
        guard let top = y.min(), let bottom = y.max(), let left = x.min(), let right = x.max() else { return .null }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
    func pane() -> PagePane? { view.subviews.compactMap { $0 as? PagePane }.first }
    /// Where the pane is, in guest pixels.
    func place() -> CGRect? {
        pane().map { pane in
            let area = view.guestScreenRect, zoom = pane.zoom
            return CGRect(x: ((pane.frame.minX - area.minX) / zoom).rounded(), y: ((area.maxY - pane.frame.maxY) / zoom).rounded(),
                          width: (pane.frame.width / zoom).rounded(), height: (pane.frame.height / zoom).rounded())
        }
    }

    await pause(Double(environment["MACXT_LIVE_BOOT"] ?? "60")!)
    try save("desktop")
    let icon = (environment["MACXT_LIVE_ICON"] ?? "928,236").split(separator: ",").compactMap { Double($0) }
    var isLive = false
    for _ in 0..<4 where !isLive {      // the Workspace may still be busy at first
        view.mouseMoved(with: event(.mouseMoved, icon[0], icon[1]))
        await pause(0.5)
        for _ in 0..<2 {
            view.mouseDown(with: event(.leftMouseDown, icon[0], icon[1]))
            await pause(0.05)
            view.mouseUp(with: event(.leftMouseUp, icon[0], icon[1]))
            await pause(0.08)
        }
        isLive = await until(20) { pane() != nil }
    }
    await pause(3)
    try save("browser")
    try #require(isLive)
    print("LIVE place", place() as Any, "seen", pane()!.inSight, "scale", window.backingScaleFactor)

    // The page itself, and the guest's own picture of it below, are in the same place.
    let web = pane()!.web
    web.loadHTMLString("""
        <title>test</title><body style='margin:0;background:#ff00ff;height:4000px'>
        <button style='position:absolute;left:100px;top:100px;width:200px;height:100px' onclick="document.title='clicked'">b</button>
        <input style='position:absolute;left:100px;top:300px;width:200px;height:40px' oninput="document.title='typed '+this.value">
        """, baseURL: nil)
    #expect(await until(20) { (try? magenta())?.isNull == false })
    await pause(2)
    try save("page")
    print("LIVE magenta", try magenta())
    #expect(try magenta() == place())

    // The mouse and the keyboard, by way of the guest.
    let at = try #require(place())
    await drag((at.minX + 200, at.minY + 150), (at.minX + 200, at.minY + 150))
    #expect(await until(5) { web.title == "clicked" })
    #expect(!view.hostCursorHidden)
    await drag((at.minX + 200, at.minY + 320), (at.minX + 200, at.minY + 320))
    await type("ok")
    #expect(await until(5) { web.title == "typed ok" })
    #expect(pane()!.hasKeys)
    view.mouseMoved(with: event(.mouseMoved, 600, 5))
    #expect(view.hostCursorHidden)

    // The wheel, straight to the page.
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -200, wheel2: 0, wheel3: 0))
    let middle = window.convertPoint(toScreen: event(.mouseMoved, at.midX, at.midY).locationInWindow)
    wheel.location = CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - middle.y)
    let turned = try #require(NSEvent(cgEvent: wheel))
    pane()!.scroll(turned)
    await pause(1)
    let top = try await web.evaluateJavaScript("scrollY") as? Double
    #expect(top == 200)
    _ = try await web.evaluateJavaScript("scrollTo(0, 0); true")

    // Off and on again from the application's menu.
    await type("l", .command)
    #expect(await until(5) { pane() == nil })
    await type("l", .command)
    #expect(await until(5) { pane() != nil })

    // The window dragged by its title: the page gives way to the guest's own picture until it is let go of.
    let before = try #require(place())
    let title = (Double(before.midX), Double(before.minY) - 40)
    let started = ProcessInfo.processInfo.systemUptime
    var moves: [(Double, CGRect)] = [], late = 0, seenApart = 0
    let watch = Task { @MainActor in
        while !Task.isCancelled {
            // The page itself, seen where its window is not any more.
            if let now = place(), let there = try? magenta(), pane()?.inSight.isEmpty == false {
                late += 1
                if there != now { seenApart += 1 }
            }
            if let now = place(), now != moves.last?.1 { moves.append((ProcessInfo.processInfo.systemUptime - started, now)) }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    await drag(title, (title.0 + 60, title.1 + 50), steps: 30)
    watch.cancel()
    print("LIVE drag", moves.map { "\(Int($0.0 * 1000)):\(Int($0.1.minX)),\(Int($0.1.minY))" })
    print("LIVE page and picture apart", seenApart, "of", late, "looks")
    #expect(seenApart == 0)
    #expect(await until(2) { pane()?.inSight.isEmpty == false })
    let after = try #require(place())
    #expect(after.origin != before.origin && after.size == before.size)
    await pause(2)
    try save("moved")
    #expect(try magenta() == after)
    print("LIVE after", after, "magenta", try magenta(), "seen", pane()!.inSight)

    // In a window of another size the page is still where the guest has it.
    if view.fits(75) {
        session.setWindowScale(75)
        await pause(0.5)
        #expect(place() == after)
        #expect(abs(web.pageZoom - 0.75) < 0.001)
        if let seen = seenOnTheMac(window) { print("LIVE on the Mac at 75%", seen) }
        session.setWindowScale(100)
        await pause(0.5)
    }
    if let seen = seenOnTheMac(window) { print("LIVE on the Mac", seen) }

    // Another application's window in front: what it covers is cut out of the page.
    let other = (environment["MACXT_LIVE_OTHER"] ?? "700,12").split(separator: ",").compactMap { Double($0) }
    await drag((other[0], other[1]), (other[0], other[1]))
    #expect(await until(5) { (pane()?.inSight.count ?? 0) > 1 })
    await pause(2)
    try save("covered")
    let parts = pane()!.inSight, w = view.screen.width, picture = try renderer.renderOffscreen(width: w, height: view.screen.height)
    print("LIVE covered", parts)
    func isPage(_ x: Double, _ y: Double) -> Bool {
        let i = (Int(after.minY + y) * w + Int(after.minX + x)) * 4
        return picture[i] > 200 && picture[i + 1] < 60 && picture[i + 2] > 200
    }
    for part in parts {     // the corners are the page's, and what lies beyond one inside the page is not
        #expect(isPage(part.minX + 1, part.minY + 1) && isPage(part.maxX - 2, part.maxY - 2), "\(part)")
        for (x, y) in [(part.minX - 2, part.midY), (part.maxX + 1, part.midY)] where x > 0 && x < after.width && !parts.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
            #expect(!isPage(x, y), "\(x), \(y)")
        }
    }

    // What a page copies is on the guest's pasteboard: pasted as an address there, it is gone to.
    let board = NSPasteboard.general        // WebKit writes to the Mac's too; it is put back as it was
    let kept = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    defer {
        board.clearContents()
        board.writeObjects(kept.map { pairs in let item = NSPasteboardItem(); pairs.forEach { item.setData($1, forType: $0) }; return item })
    }
    let title2 = (Double(after.minX) + 60, Double(after.minY) - 40)     // the window to the front again
    await drag(title2, title2)
    for (way, act) in [("button", "navigator.clipboard.writeText(document.title + 'button')"),
                       ("old-button", "const t = document.createElement('textarea'); t.value = document.title + 'old-button'; document.body.append(t); t.select(); document.execCommand('copy'); t.remove()"),
                       ("command", "getSelection().selectAllChildren(document.getElementById('p'))")] {
        let start = "data:text/html,pasted-by-"
        web.loadHTMLString("<title>\(start)</title><button style='position:absolute;left:100px;top:100px;width:200px;height:100px' onclick=\"\(act)\">b</button><p id=p>\(start)command</p>", baseURL: URL(string: "https://example.com"))
        await pause(2)
        await drag((after.minX + 200, after.minY + 150), (after.minX + 200, after.minY + 150))
        if way == "command" { await type("c", .command) }
        await pause(1)
        try save("copied-\(way)")
        board.clearContents()       // so that nothing can come from there
        await drag((after.minX + 460, after.minY - 17), (after.minX + 460, after.minY - 17))
        await type("a", .command)
        await type("v", .command)
        await pause(0.5)
        try save("pasted-\(way)")
        await type("\r")
        #expect(await until(8) { web.url?.absoluteString == start + way }, "\(way): \(web.url?.absoluteString ?? "none")")
    }
    session.reset()
    #expect(pane() == nil)
}

/// Stays off every screen, where `GuestView.setScale` would bring it back, so that the test
/// does not get in the way of whoever is using the Mac.
private final class OffScreenWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: frameRect.size), display: flag)
    }
}

/// The part of a window that shows the test page's magenta, as the Mac's window server has it, in points
/// from the content's top left; nil where a program may not look.
@MainActor private func seenOnTheMac(_ window: NSWindow) -> CGRect? {
    typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
          let image = unsafeBitCast(symbol, to: Take.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return nil }
    let bitmap = NSBitmapImageRep(cgImage: image), scale = Double(bitmap.pixelsWide) / window.frame.width
    var found = CGRect.null
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: min(bitmap.pixelsWide, Int(1000 * scale)), by: 2) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent > 0.8, color.greenComponent < 0.35, color.blueComponent > 0.8 else { continue }
            found = found.union(CGRect(x: Double(x) / scale, y: Double(y) / scale - (window.frame.height - window.contentLayoutRect.height), width: 1, height: 1))
        }
    }
    return found
}
