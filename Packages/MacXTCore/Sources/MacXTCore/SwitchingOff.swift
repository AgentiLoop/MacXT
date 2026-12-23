// Ending a machine without harm to its disk. From CLEANROOM_SPEC.md 7.9.
// Manual: none; what NEXTSTEP and OPENSTEP do when the Power key is pressed was measured there.
//
// A guest that is cut off leaves its file system unfinished. So whatever would end one that is
// running (quitting, closing the window, Start, Reset) first offers to have it switch itself off: MacXT
// presses the keyboard's Power key, NeXTSTEP asks whether that is meant, and when the machine is off
// MacXT goes on with what was asked of it.

import AppKit

extension EmulatorSession {
    /// What would end the machine.
    enum Errand: Equatable {
        case quit, close, start, reset

        var title: String {
            switch self {
            case .quit: "Shut down NeXTSTEP before quitting?"
            case .close: "Shut down NeXTSTEP before closing its window?"
            case .start: "Shut down NeXTSTEP before starting again?"
            case .reset: "Shut down NeXTSTEP before the reset?"
            }
        }

        /// The button that goes on without a shutdown.
        var anyway: String {
            switch self {
            case .quit: "Quit Anyway"
            case .close: "Close Anyway"
            case .start: "Start Anyway"
            case .reset: "Reset Anyway"
            }
        }

        /// What happens once the machine is off.
        var sequel: String {
            switch self {
            case .quit: "MacXT then quits"
            case .close: "the window then closes"
            case .start, .reset: "it then starts again"
            }
        }
    }

    enum Answer { case shutDown, anyway, cancel }

    /// An errand that waits for the machine to be off.
    struct Waiting {
        let errand: Errand
        var since: Double
    }

    /// The question is NeXTSTEP's to ask and its user's to answer: if the answer was no, nothing says
    /// so, and an errand that waited longer would come as a surprise at the next shutdown.
    static let patience = 120.0

    /// Whether the errand may be done now. If not, it was called off, or is done when the guest has
    /// switched the machine off.
    func mayEndMachine(for errand: Errand) -> Bool {
        guard guestIsAtWork else { return true }
        if emulator?.latest().shuttingDown == true {
            wait(for: errand)
            return false
        }
        switch askBeforeEnding(errand) {
        case .anyway: return true
        case .cancel: return false
        case .shutDown:
            wait(for: errand)
            pressPowerKey()
            say("Answer NeXTSTEP's question to turn it off; \(errand.sequel)")
            return false
        }
    }

    private func wait(for errand: Errand) { waiting = Waiting(errand: errand, since: ProcessInfo.processInfo.systemUptime) }

    /// The keyboard's Power key. As on a NeXT it switches the machine on, too.
    func pressPowerKey() {
        guard hasMachine, emulator?.latest().failure == nil else { return start() }
        // A paused guest could not answer.
        if !running { togglePause() }
        emulator?.send(.powerKey)
    }

    /// Looks whether the machine is off and something waits for it.
    func seeToErrand(_ latest: Emulator.Snapshot, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard let waiting else { return }
        if latest.failure != nil {
            self.waiting = nil
            guard latest.failure == Self.poweredDown else { return }
            // Not from within the drawing of a picture, which this is called from.
            DispatchQueue.main.async { [self] in perform(waiting.errand) }
        } else if latest.shuttingDown {
            self.waiting?.since = now
        } else if now - waiting.since > Self.patience {
            self.waiting = nil
            say(nil)
        }
    }

    private func perform(_ errand: Errand) {
        switch errand {
        case .quit: quit()
        case .close: closeWindow()
        case .start: start()
        case .reset: reset()
        }
    }

    static func ask(_ errand: Errand) -> Answer {
        let alert = NSAlert()
        alert.messageText = errand.title
        alert.informativeText = "It is still running, and cutting it off can damage its disk. MacXT can press its Power key: NeXTSTEP asks whether to turn it off, and \(errand.sequel)."
        for button in ["Shut Down", "Cancel", errand.anyway] { alert.addButton(withTitle: button) }
        alert.buttons[2].hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .shutDown
        case .alertThirdButtonReturn: return .anyway
        default: return .cancel
        }
    }
}

/// Asked when MacXT is to quit, by its user or by the Mac shutting down.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        EmulatorSession.all.allObjects.allSatisfy { $0.mayEndMachine(for: .quit) } ? .terminateNow : .terminateCancel
    }
}

/// Stands before a window's own delegate, which SwiftUI needs, to be asked first when it is to close.
@MainActor final class CloseGuard: NSObject, NSWindowDelegate {
    private weak var window: NSWindow?
    /// Set and asked on the main thread; the two overrides below are not marked as belonging to it.
    private nonisolated(unsafe) weak var original: (any NSWindowDelegate)?
    var mayClose: () -> Bool = { true }
    var closes: () -> Void = {}

    func watch(_ newWindow: NSWindow) {
        guard newWindow.delegate !== self else { return }
        (window, original) = (newWindow, newWindow.delegate)
        newWindow.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        mayClose() && original?.windowShouldClose?(sender) ?? true
    }

    func windowWillClose(_ notification: Notification) {
        closes()
        original?.windowWillClose?(notification)
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) ?? false
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { original }
}
