// Clean-room guest services on gateway ports 3334/3335: system report, clipboard copy,
// and uptime. First written from the application's CLEANROOM_SPEC.md (3.10, repository root);
// now specified in this module's CLEANROOM_SPEC.md (2.1, 2.2, 3.1, 3.3). The report itself is
// built by MacXTCore (SystemInfoReport) from the running machine; these services only send text.
// Manual: none; the services and their protocol are MacXT's own.

import AppKit
import Foundation
import UserModeNetwork

/// Port 3334: the report, once, then the connection ends.
public final class SystemInfoService: GuestService {
    public static let port: UInt16 = 3334

    private let text: String

    public init(text: String) { self.text = text }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        send(Data(text.utf8))
        close()
    }

    public func received(_ data: Data) {}
    public func drained() {}
    public func closed() {}
}

/// Port 3335: COPY copies the host report; COPY <bytes> accepts a bounded complete
/// guest report (grammar in `ClipboardRequest`). TIME answers host uptime.
public final class SystemInfoClipboardService: GuestService {
    public static let port: UInt16 = 3335

    private let text: String
    private let copy: @MainActor @Sendable (String) -> Bool
    private var parser = ClipboardRequest.Parser()
    private var done = false
    private var reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void)?

    public init(text: String, copy: @escaping @MainActor @Sendable (String) -> Bool = { text in
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }) {
        self.text = text
        self.copy = copy
    }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        reply = (send, close)
    }

    public func received(_ data: Data) {
        guard !done, let reply else { return }
        switch parser.feed(data) {
        case .incomplete:
            return
        case .rejected:
            finish(reply, with: nil)
        case .complete(.time):
            finish(reply, with: String(format: "TIME %.9f\n", ProcessInfo.processInfo.systemUptime))
        case .complete(.copyHostReport):
            copyReport(text, reply: reply)
        case .complete(.copyGuestReport(let report)):
            copyReport(report, reply: reply)
        }
    }

    private func copyReport(_ text: String, reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void)) {
        done = true
        let copy = self.copy
        Task { @MainActor in
            reply.send(Data((copy(text) ? "OK\n" : "ERROR\n").utf8))
            reply.close()
        }
    }

    private func finish(_ reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void), with answer: String?) {
        done = true
        if let answer { reply.send(Data(answer.utf8)) }
        reply.close()
    }

    public func drained() {}

    public func closed() {
        done = true
        reply = nil
    }
}
