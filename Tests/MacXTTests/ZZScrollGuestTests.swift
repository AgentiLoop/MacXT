import AppKit
import GuestScreen
import M68K
import MetalKit
import SCSITargetKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The wheel in a NeXTSTEP that is running. Opt-in: MACXT_SCROLL_ROM and MACXT_SCROLL_HD name a
// ROM and a disk whose desktop comes up by itself, with Edit fifth in the dock (a copy
// is used); MACXT_SCROLL_BOOT the seconds it takes (60), MACXT_SCROLL_OUT a folder for pictures.

@MainActor private final class Desk {
    let machine: NeXTMachine
    let view: GuestView
    let renderer: MetalDisplay
    let window: NSWindow
    private let copy: URL
    deinit { try? FileManager.default.removeItem(at: copy) }

    static let boot = Double(ProcessInfo.processInfo.environment["MACXT_SCROLL_BOOT"] ?? "") ?? 60

    init(color: Bool, running seconds: Double = boot) throws {
        let env = ProcessInfo.processInfo.environment
        copy = FileManager.default.temporaryDirectory.appending(path: "scroll-\(UUID().uuidString).img")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(env["MACXT_SCROLL_HD"])), to: copy)
        let disk = try SCSITarget(writableDisk: copy)
        machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_SCROLL_ROM"]))), model: .m68040,
                                  machine: MachineType(color: color, turbo: false), scsiTargets: [0: disk])
        machine.clockSeconds = 1_800_000_000
        machine.blocks = MC68040BlockCache()
        renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 832), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = GuestView(frame: window.contentView!.bounds, device: renderer.device)
        view.isPaused = true
        window.contentView = view
        renderer.onPictureAvailabilityChange = { [weak view] in view?.hasGuestPicture = $0 }
        view.clock = { [weak self] in self.map { Double($0.machine.instructions) / Double($0.machine.instructionsPerSecond) } ?? 0 }
        view.guestPicture = { [weak self] in self?.renderer.picture }
        view.onInput = { [weak self] input in
            guard let machine = self?.machine else { return }
            switch input {
            case let .key(code, modifiers, down): machine.key(code, modifiers: modifiers, down: down)
            case let .move(dx, dy): machine.mouseMove(dx: dx, dy: dy)
            case let .moveAlone(dx, dy): machine.mouseMoveAlone(dx: dx, dy: dy)
            case let .button(left, down): machine.mouseButton(left: left, down: down)
            case .powerKey: machine.pressPowerKey()
            }
        }
        try run(seconds)
    }

    func run(_ seconds: Double) throws {
        try machine.run(instructions: machine.instructions(forMicroseconds: Int(seconds * 1e6)), skippingIdle: true)
        renderer.upload(video: Array(machine.video.prefix(machine.pictureBytes)), color: machine.color, turbo: false, screen: .standard)
    }

    private func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: Double(x) + 0.5, y: 831.5 - Double(y)), modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    }
    func point(_ x: Int, _ y: Int) throws { view.mouseMoved(with: event(.mouseMoved, x, y)); try run(0.6) }
    func click(_ x: Int, _ y: Int, times: Int = 1) throws {
        try point(x, y)
        for _ in 0..<times {
            view.mouseDown(with: event(.leftMouseDown, x, y)); try run(0.05)
            view.mouseUp(with: event(.leftMouseUp, x, y)); try run(0.05)
        }
    }
    func type(_ codes: [UInt8], modifiers: UInt8 = 0) throws {
        for code in codes {
            machine.key(code, modifiers: modifiers, down: true); machine.key(code, modifiers: modifiers, down: false)
            try run(0.06)
        }
    }
    /// Text of these letters, a capital with Shift.
    func type(_ text: String) throws {
        let keys: [Character: UInt8] = ["a": 0x39, "b": 0x35, "c": 0x33, "d": 0x3B, "e": 0x44, "i": 0x06, "k": 0x3E, "l": 0x2D, "m": 0x36, "n": 0x37, "o": 0x07, "p": 0x08, "r": 0x45, "s": 0x3A, "t": 0x48, "u": 0x46, "v": 0x34, "x": 0x32, "y": 0x47, "/": 0x30]
        for letter in text { try type([#require(keys[Character(letter.lowercased())])], modifiers: letter.isUppercase ? 2 : 0) }
    }
    /// Opens a file in Edit, or shows where it would be.
    func edit(_ file: String) throws {
        try click(1088, 288, times: 2)
        try run(9)
        try type([0x07], modifiers: 8)
        try run(4)
        try type(file)
        try type([0x2A])
        try run(8)
    }
    func snap(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["MACXT_SCROLL_OUT"] else { return }
        _ = Windowless.writePNG(machine.rgbaFrame(), width: 1120, height: 832, to: folder + "/" + name + ".png")
    }

    func rows() -> [[UInt8?]] {
        let picture = renderer.picture!
        return (76..<492).map { y in (210..<640).map { picture.level($0, y) } }
    }
    /// How far the text of the window has gone up from `before`.
    func moved(from before: [[UInt8?]]) -> Int {
        let after = rows(), blank = [UInt8?](repeating: 3, count: 430)
        return (-380...380).max { a, b in
            func same(_ d: Int) -> Int { (0..<416).filter { $0 + d >= 0 && $0 + d < 416 && before[$0 + d] == after[$0] && after[$0] != blank }.count }
            return same(a) < same(b)
        }!
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCROLL_HD"] != nil), arguments: [false, true])
@MainActor func theWheelScrollsWhatIsUnderThePointer(color: Bool) throws {
    let desk = try Desk(color: color), name = color ? "color" : "gray"
    try desk.edit("/etc/disktab")
    try desk.point(400, 300)
    desk.snap(name + "0")
    let picture = try #require(desk.renderer.picture)
    let scroller = try #require(NeXTScroller.find(.vertical, at: 400, 300, in: picture))
    print("SCROLL", scroller, scroller.reach)
    let began = ProcessInfo.processInfo.systemUptime
    for _ in 0..<100 { _ = NeXTScroller.find(.vertical, at: 680, 300, in: picture); _ = NeXTScroller.find(.vertical, at: 900, 600, in: picture) }
    print("SCROLL microseconds a look:", (ProcessInfo.processInfo.systemUptime - began) * 5000)
    // Nothing of the File Viewer's behind it, nor of the desktop's.
    #expect(NeXTScroller.find(.vertical, at: 900, 300, in: picture) == nil)
    #expect(NeXTScroller.find(.vertical, at: 900, 600, in: picture) == nil)
    #expect(NeXTScroller.find(.horizontal, at: 400, 300, in: picture) == nil)

    // Two fingers, a bit in each frame.
    var before = desk.rows()
    for _ in 0..<20 { desk.view.scroll(dx: 0, dy: -6); try desk.run(0.016) }
    try desk.run(1)
    desk.snap(name + "1")
    let down = desk.moved(from: before)
    print("SCROLL down 120:", down)
    #expect(abs(down - 120) <= 8)
    desk.view.endScrolling()
    try desk.run(0.5)
    #expect(abs(desk.moved(from: before) - down) <= 0)
    // And back, with a flick: far more than there is.
    before = desk.rows()
    for _ in 0..<10 { desk.view.scroll(dx: 0, dy: 60); try desk.run(0.016) }
    try desk.run(1)
    desk.view.endScrolling()
    try desk.run(0.5)
    desk.snap(name + "2")
    let up = desk.moved(from: before)
    print("SCROLL up to the top:", up)
    #expect(up == -down)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCROLL_HD"] != nil), arguments: [true, false])
@MainActor func aLongDocumentGoesByLinesAndByTheKnob(longest: Bool) throws {
    let desk = try Desk(color: false), name = longest ? "termcap" : "rc"
    try desk.edit(longest ? "/etc/termcap" : "/etc/rc")
    if longest { try desk.run(20) }
    try desk.point(400, 300)
    desk.snap(name + "0")
    func scroller() throws -> NeXTScroller {
        let picture = try #require(desk.renderer.picture)
        return try #require(NeXTScroller.find(.vertical, at: 400, 300, in: picture))
    }
    let start = try scroller()
    print("SCROLL", name, start, start.reach)
    // Slowly: line by line, none lost.
    var before = desk.rows()
    for _ in 0..<18 { desk.view.scroll(dx: 0, dy: -5); try desk.run(0.05) }
    try desk.run(0.6)
    desk.view.endScrolling()
    try desk.run(0.5)
    desk.snap(name + "1")
    let lines = desk.moved(from: before)
    print("SCROLL", name, "90 slowly:", lines)
    #expect(lines == 84)
    // Quickly.
    for _ in 0..<30 { desk.view.scroll(dx: 0, dy: -100); try desk.run(0.016) }
    try desk.run(0.5)
    desk.snap(name + "2")
    let far = try scroller()
    print("SCROLL", name, "3000 quickly:", Double(far.knob.lowerBound - start.knob.lowerBound) * start.reach)
    #expect(far.knob.lowerBound > start.knob.lowerBound)
    // The pointer is where it was: the next wheel still finds the scroller, and goes back to the top.
    desk.view.endScrolling()
    try desk.run(0.5)
    before = desk.rows()
    for _ in 0..<30 { desk.view.scroll(dx: 0, dy: 400); try desk.run(0.016) }
    desk.view.endScrolling()
    try desk.run(1)
    #expect(try scroller().knob == start.knob)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCROLL_HD"] != nil))
@MainActor func theWheelScrollsSidewaysToo() throws {
    let desk = try Desk(color: false)
    // The Open panel's browser, further in than it has columns.
    try desk.edit("/NextLibrary/Documentation/NextDev/")
    // An alert says that there is no such file, and lies over the browser: nothing to scroll there.
    try desk.point(500, 270)
    let covered = try #require(desk.renderer.picture)
    #expect(NeXTScroller.find(.horizontal, at: 500, 270, in: covered) == nil)
    try desk.type([0x2A])
    try desk.run(2)
    desk.snap("side0")
    func scroller() throws -> NeXTScroller {
        let picture = try #require(desk.renderer.picture)
        return try #require(NeXTScroller.find(.horizontal, at: 500, 270, in: picture))
    }
    let start = try scroller()
    print("SCROLL side", start, start.reach)
    // The first column has a scroller of its own, the second needs none.
    let picture = try #require(desk.renderer.picture)
    #expect(NeXTScroller.find(.vertical, at: 500, 270, in: picture)?.back == 319)
    #expect(NeXTScroller.find(.vertical, at: 650, 270, in: picture) == nil)
    for _ in 0..<20 { desk.view.scroll(dx: 15, dy: 1); try desk.run(0.016) }
    desk.view.endScrolling()
    try desk.run(1)
    desk.snap("side1")
    let left = try scroller()
    print("SCROLL side to the left", left)
    #expect(left.knob.lowerBound < start.knob.lowerBound)
}

/// The mouse moves over the window while NeXTSTEP starts, which drops it: the pointers come together
/// with the first movement on the desktop. With the check off (as while paused) they stay apart.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCROLL_HD"] != nil), arguments: [false, true], [true, false])
@MainActor func thePointerIsUnderTheMacsAfterAStartup(color: Bool, checked: Bool) async throws {
    let desk = try Desk(color: color, running: 15)
    if !checked { desk.view.guestIsPaused = { true } }
    func point(_ x: Int, _ y: Int) async throws {
        try desk.point(x, y)
        try await Task.sleep(for: .milliseconds(1400))
        try desk.run(0.6)
    }
    for x in [500, 640, 300] { try await point(x, 420) }
    try desk.run(Desk.boot)
    try await point(520, 560)
    let one = try #require(desk.renderer.picture)
    try await point(700, 640)
    let two = try #require(desk.renderer.picture)
    let together = !one.matches(two, around: (520, 560)) && !one.matches(two, around: (700, 640))
    print("POINTER color \(color) checked \(checked): together \(together)")
    #expect(together == checked)
}
