import AppKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// A ROM that plays a kernel as far as the Power key goes: it lets the clock chip's interrupt
/// through, waits, and at that has the chip switch the machine off. `deaf`: it takes the interrupt
/// back by reading the chip's status, as a guest does whose user says no.
private func kernel(deaf: Bool = false) throws -> URL {
    var rom = Data(repeating: 0, count: 128 * 1024)
    func put(_ bytes: [UInt8], _ at: Int) { rom.replaceSubrange(at..<at + bytes.count, with: bytes) }
    put([4, 1, 0, 0, 0, 0, 1, 0], 0)
    put([0, 0, 2, 0], 27 * 4)                                       // level 3
    put([0x23, 0xFC, 0, 0, 0, 4, 0x02, 0x00, 0x78, 0x00,            // MOVE.L #4,$02007800
         0x46, 0xFC, 0x20, 0x00, 0x60, 0xFE], 0x100)                // MOVE #$2000,SR; BRA.S to itself
    var program: [UInt8] = []
    func line(_ value: UInt8) { program += [0x13, 0xFC, 0x00, value, 0x02, 0x00, 0xD0, 0x02] }
    line(0); line(1)
    for byte in deaf ? [UInt8(0x30), 0] : [0xB2, 0x40] {
        for bit in (0..<8).reversed() { let data = (byte >> UInt8(bit) & 1) << 2; line(3 | data); line(1 | data) }
    }
    line(0)
    put(program + [0x4E, 0x73], 0x200)                              // RTE
    let url = FileManager.default.temporaryDirectory.appending(path: "kernel-\(UUID().uuidString).rom")
    try rom.write(to: url)
    return url
}

@MainActor private func wait(for condition: () -> Bool, _ session: EmulatorSession) async throws {
    for _ in 0..<1000 where !condition() {
        try await Task.sleep(for: .milliseconds(5))
        session.refresh()
    }
    #expect(condition())
}

@Test func thePowerKeyIsAnInterruptUntilTheStatusIsRead() throws {
    let url = try kernel(deaf: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let machine = try NeXTMachine(rom: Data(contentsOf: url), model: .m68040)
    try machine.run(instructions: 2000, skippingIdle: true)
    #expect(machine.hearsPowerKey == true && machine.bus.board.pendingInterruptBits & 4 == 0)
    machine.pressPowerKey()
    #expect(machine.bus.board.pendingInterruptBits & 4 != 0)
    try machine.run(instructions: 2000, skippingIdle: true)
    #expect(machine.bus.board.pendingInterruptBits & 4 == 0)
    machine.pressPowerKey()
    machine.bus.resetDevices()
    #expect(machine.bus.board.pendingInterruptBits & 4 == 0 && machine.hearsPowerKey == false)
    // What NEXTSTEP lets through while it asks on the console.
    try machine.bus.writeLong(0xA401_908B, at: 0x0200_7800)
    #expect(machine.hearsPowerKey == nil)
}

@MainActor @Test func aRunningGuestIsNotCutOffUnasked() async throws {
    let url = try kernel()
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession(arguments: ["MacXT"])
    var asked: [EmulatorSession.Errand] = [], answer = EmulatorSession.Answer.cancel, quits = 0, closes = 0
    session.askBeforeEnding = { asked.append($0); return answer }
    session.quit = { quits += 1 }
    session.closeWindow = { closes += 1 }
    #expect(session.mayEndMachine(for: .quit) && asked.isEmpty)     // nothing runs
    session.romURL = url
    session.start()
    try await wait(for: { session.guestIsAtWork }, session)
    #expect(!session.mayEndMachine(for: .quit) && asked == [.quit] && session.waiting == nil)
    answer = .anyway
    #expect(session.mayEndMachine(for: .reset) && asked == [.quit, .reset] && session.waiting == nil)
    // A paused guest hears the key, too.
    session.togglePause()
    answer = .shutDown
    #expect(!session.mayEndMachine(for: .quit) && session.running && session.notice?.contains("MacXT then quits") == true)
    try await wait(for: { quits == 1 }, session)
    #expect(session.notice == "Safe to quit MacXT" && session.waiting == nil && session.mayEndMachine(for: .quit) && asked.count == 3)
    // Switched off, the key switches it on; and the other errands.
    session.pressPowerKey()
    try await wait(for: { session.guestIsAtWork }, session)
    #expect(!session.mayEndMachine(for: .close))
    try await wait(for: { closes == 1 }, session)
    session.pressPowerKey()
    // Each of these two leaves a machine that runs.
    for errand in [EmulatorSession.Errand.start, .reset] {
        try await wait(for: { session.guestIsAtWork }, session)
        #expect(!session.mayEndMachine(for: errand))
        try await wait(for: { session.waiting == nil }, session)
        try await wait(for: { session.guestIsAtWork }, session)
    }
    #expect(quits == 1 && closes == 1)
}

/// The user told NeXTSTEP no: the errand does not come back at a later shutdown.
@MainActor @Test func anErrandDoesNotWaitForEver() async throws {
    let url = try kernel(deaf: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession(arguments: ["MacXT"])
    session.askBeforeEnding = { _ in .shutDown }
    session.quit = { Issue.record("it did not switch off") }
    session.romURL = url
    session.start()
    try await wait(for: { session.guestIsAtWork }, session)
    #expect(!session.mayEndMachine(for: .quit))
    let since = try #require(session.waiting?.since)
    var latest = try #require(session.emulator?.latest())
    // Shutting down takes as long as it takes.
    latest.shuttingDown = true
    session.seeToErrand(latest, now: since + 500)
    #expect(session.waiting != nil)
    latest.shuttingDown = false
    session.seeToErrand(latest, now: since + 500 + EmulatorSession.patience)
    #expect(session.waiting != nil)
    session.seeToErrand(latest, now: since + 501 + EmulatorSession.patience)
    #expect(session.waiting == nil && session.notice == nil)
}

@MainActor @Test func aSessionLetGoOfStopsItsMachine() async throws {
    let url = try kernel()
    defer { try? FileManager.default.removeItem(at: url) }
    weak var emulator: Emulator?
    do {
        let session = EmulatorSession(arguments: ["MacXT"])
        session.romURL = url
        session.start()
        try await wait(for: { session.guestIsAtWork }, session)
        emulator = session.emulator
        #expect(emulator != nil)
    }
    for _ in 0..<400 where emulator != nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(emulator == nil)
}

@MainActor @Test func aWindowAsksItsGuardAndThenItsOwnDelegate() {
    final class Own: NSObject, NSWindowDelegate {
        var log: [String] = [], closes = true
        func windowShouldClose(_ sender: NSWindow) -> Bool { log.append("close"); return closes }
        func windowDidResize(_ notification: Notification) { log.append("resize") }
        func windowWillClose(_ notification: Notification) { log.append("closed") }
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let own = Own(), guardian = CloseGuard()
    window.delegate = own
    guardian.watch(window)
    guardian.watch(window)
    #expect(window.delegate === guardian)
    guardian.mayClose = { false }
    #expect(!guardian.windowShouldClose(window) && own.log == [])
    guardian.mayClose = { true }
    #expect(guardian.windowShouldClose(window) && own.log == ["close"])
    own.closes = false
    #expect(!guardian.windowShouldClose(window))
    window.setContentSize(NSSize(width: 200, height: 200))
    #expect(own.log.last == "resize" && !guardian.responds(to: #selector(NSWindowDelegate.windowDidMove(_:))))
    guardian.closes = { own.log.append("told") }
    window.close()
    #expect(own.log.suffix(2) == ["told", "closed"])
}

/// SwiftUI keeps the session of a closed window: its machine must not keep the disks from the next window.
@MainActor @Test func aClosedWindowGivesItsDisksToTheNextOne() async throws {
    let url = try kernel(), disk = FileManager.default.temporaryDirectory.appending(path: "closed-\(UUID().uuidString).img")
    try Data(count: 1 << 20).write(to: disk)
    defer { for file in [url, disk] { try? FileManager.default.removeItem(at: file) } }
    func open() -> (EmulatorSession, GuestView) {
        let session = EmulatorSession(arguments: ["MacXT"]), view = GuestView(frame: .zero, device: session.renderer?.device)
        session.attach(view)
        (session.soundOn, session.microphoneOn, session.networkOn) = (false, false, false)
        (session.romURL, session.hardDiskURL) = (url, disk)
        return (session, view)
    }
    let (first, firstView) = open()
    first.start()
    try await wait(for: { first.hasMachine }, first)
    let (second, _) = open()
    second.start()
    try await wait(for: { !second.checkingDisk }, second)
    #expect(!second.hasMachine && second.notice?.contains("in use") == true)
    firstView.closeGuard.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    #expect(!first.hasMachine && first.emulator == nil)
    for _ in 0..<200 where !second.hasMachine {       // the emulation thread lets go of the disk in its own time
        second.start()
        try await wait(for: { !second.checkingDisk }, second)
    }
    #expect(second.hasMachine && second.notice == nil)
    second.windowClosed()

    // Closed while its disk is checked: nothing starts afterwards.
    let (third, thirdView) = open()
    third.start()
    #expect(third.checkingDisk)
    thirdView.closeGuard.closes()
    try await wait(for: { !third.checkingDisk }, third)
    #expect(!third.hasMachine)
}
