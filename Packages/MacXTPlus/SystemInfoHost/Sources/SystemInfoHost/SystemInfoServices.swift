// Clean-room guest services on gateway ports 3334/3335: system report, clipboard copy,
// and uptime, written from CLEANROOM_SPEC.md (3.10) only. The report itself is built by
// MacXTCore (SystemInfoReport) from the running machine; these services only send text.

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
/// guest report. TIME answers host uptime.
public final class SystemInfoClipboardService: GuestService {
    public static let port: UInt16 = 3335
    private static let maximumReport = 8192

    private let text: String
    private let copy: @MainActor @Sendable (String) -> Bool
    private var typed = Data()
    private var payloadLength: Int?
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
        guard data.count <= Self.maximumReport + 16 - typed.count else { return finish(reply, with: nil) }
        typed += data
        if payloadLength == nil {
            guard let newline = typed.firstIndex(of: 10) else {
                if typed.count > 15 { finish(reply, with: nil) }
                return
            }
            guard let command = String(data: typed.prefix(upTo: newline), encoding: .utf8) else {
                return finish(reply, with: nil)
            }
            let body = Data(typed.suffix(from: typed.index(after: newline)))
            if command.hasPrefix("COPY ") {
                let digits = command.dropFirst(5)
                guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      let length = Int(digits), length > 0, length <= Self.maximumReport else {
                    return finish(reply, with: nil)
                }
                payloadLength = length
                typed = body
            } else {
                guard body.isEmpty else { return finish(reply, with: nil) }
                switch command {
                case "TIME":
                    finish(reply, with: String(format: "TIME %.9f\n", ProcessInfo.processInfo.systemUptime))
                case "COPY":
                    copyReport(self.text, reply: reply)
                default:
                    finish(reply, with: nil)
                }
                return
            }
        }
        guard let length = payloadLength else { return }
        guard typed.count <= length else { return finish(reply, with: nil) }
        guard typed.count == length else { return }
        guard let text = String(data: typed, encoding: .utf8),
              text.hasPrefix("MacXT System Info\n"), !text.utf8.contains(0) else {
            return finish(reply, with: nil)
        }
        copyReport(text, reply: reply)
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
