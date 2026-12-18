import AppKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine
@testable import GuestBrowserHost

private func key(_ type: NSEvent.EventType, code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: text, charactersIgnoringModifiers: text.lowercased(), isARepeat: repeated, keyCode: code))
}

/// A view in a window that is never shown, and what it sends the machine.
@MainActor private final class Keyboard {
    let view = GuestView(frame: .zero, device: nil)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
    var sent: [String] = []

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.onInput = { [unowned self] in sent.append("\($0)") }
    }

    func taken(by name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: name == NSWindow.didResignKeyNotification ? window : nil)
    }
}

/// The Mac does not report the release of a key to the view once a menu is open, another
/// window has the keyboard or another application is in front. The machine would repeat
/// such a key for as long as it runs, so the view releases it.
@MainActor @Test(arguments: [NSMenu.didBeginTrackingNotification, NSApplication.didResignActiveNotification,
                             NSWindow.didResignKeyNotification])
func keysHeldAreReleasedInTheMachineWhenTheKeyboardIsTaken(by name: Notification.Name) throws {
    let keyboard = Keyboard()
    keyboard.view.keyDown(with: try key(.keyDown, code: 0, "a"))
    keyboard.view.keyDown(with: try key(.keyDown, code: 0, "a", repeated: true))
    keyboard.view.keyDown(with: try key(.keyDown, code: 1, "s"))
    keyboard.view.keyUp(with: try key(.keyUp, code: 1, "s"))
    #expect(keyboard.sent == ["key(57, modifiers: 0, down: true)", "key(58, modifiers: 0, down: true)", "key(58, modifiers: 0, down: false)"])
    keyboard.sent = []
    keyboard.taken(by: name)
    #expect(keyboard.sent == ["key(57, modifiers: 0, down: false)"])
    // Once is enough.
    keyboard.sent = []
    keyboard.taken(by: name)
    #expect(keyboard.sent == [])
}

@MainActor @Test func modifiersHeldAreReleasedInTheMachineWhenAMenuOpens() throws {
    let keyboard = Keyboard()
    keyboard.view.flagsChanged(with: try key(.flagsChanged, code: 56, "", flags: .shift))
    keyboard.view.keyDown(with: try key(.keyDown, code: 0, "A", flags: .shift))
    #expect(keyboard.sent == ["key(0, modifiers: 2, down: true)", "key(57, modifiers: 2, down: true)"])
    keyboard.sent = []
    keyboard.taken(by: NSMenu.didBeginTrackingNotification)
    #expect(keyboard.sent == ["key(57, modifiers: 2, down: false)", "key(0, modifiers: 0, down: false)"])
    // Shift is still down on the Mac's keyboard: the next key says so, and its release
    // then reaches the machine.
    keyboard.sent = []
    keyboard.view.keyDown(with: try key(.keyDown, code: 1, "S", flags: .shift))
    keyboard.view.keyUp(with: try key(.keyUp, code: 1, "S", flags: .shift))
    keyboard.view.flagsChanged(with: try key(.flagsChanged, code: 56, ""))
    #expect(keyboard.sent == ["key(58, modifiers: 2, down: true)", "key(58, modifiers: 2, down: false)", "key(0, modifiers: 0, down: false)"])
}

private final class MenuTarget: NSObject {
    var chosen = 0
    @objc func choose(_ sender: Any?) { chosen += 1 }
}

/// WebKit hands a key the page has no use for back to the application, which looks for
/// it among the shortcuts of the Mac's menus. A key pressed in the machine is not one of
/// the Mac's: it must not choose a menu item.
@MainActor @Test func keysThePageDoesNotTakeDoNotReachTheMacsMenus() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let application = NSApplication.shared
    let target = MenuTarget()
    let item = NSMenuItem(title: "Zoom", action: #selector(MenuTarget.choose), keyEquivalent: "z")
    item.keyEquivalentModifierMask = []
    item.target = target
    let top = NSMenuItem(), menu = NSMenu()
    top.submenu = NSMenu(title: "Test")
    try #require(top.submenu).addItem(item)
    menu.addItem(top)
    let menuBefore = application.mainMenu
    application.mainMenu = menu
    defer { application.mainMenu = menuBefore }

    let page = WebPage(width: 320, height: 200)
    defer { page.close() }
    let html = "<body>nothing to type in<script>window.keys = 0; addEventListener('keydown', () => keys++)</script></body>"
    page.go(to: "data:text/html," + (try #require(html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))))
    func keys() async -> Int { (try? await page.view.evaluateJavaScript("window.keys")) as? Int ?? -1 }
    for _ in 0..<100 where await keys() != 0 { try await Task.sleep(nanoseconds: 50_000_000) }
    try #require(await keys() == 0)
    page.key(down: true, set: 0, character: Int(UInt8(ascii: "z")), flags: 0)
    page.key(down: false, set: 0, character: Int(UInt8(ascii: "z")), flags: 0)
    for _ in 0..<100 where await keys() != 1 { try await Task.sleep(nanoseconds: 50_000_000) }
    // The page saw the key; what it did not take has come back by now.
    try #require(await keys() == 1)
    try await Task.sleep(nanoseconds: 500_000_000)
    #expect(target.chosen == 0)
    // A key the page does take still arrives.
    _ = try? await page.view.evaluateJavaScript("document.body.innerHTML = '<input id=field>'; document.getElementById('field').focus()")
    page.key(down: true, set: 0, character: Int(UInt8(ascii: "z")), flags: 0)
    page.key(down: false, set: 0, character: Int(UInt8(ascii: "z")), flags: 0)
    func typed() async -> String { (try? await page.view.evaluateJavaScript("document.getElementById('field').value")) as? String ?? "" }
    for _ in 0..<100 where await typed().isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
    #expect(await typed() == "z")
}
