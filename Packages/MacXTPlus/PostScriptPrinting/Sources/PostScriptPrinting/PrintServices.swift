// The two ways a job comes in on the guest's network: the line printer daemon, on port 515, and a
// plain connection, on port 9100. From CLEANROOM_SPEC.md, 3.2 and 3.6.
// Manual: RFC 1179. Printing on port 9100 is a custom with no manual ([compat]).

import Foundation
import UserModeNetwork

public extension UserNetwork {
    /// Connects `printer` to the network, where NeXTSTEP finds it by itself if this comes before it
    /// starts.
    func attach(_ printer: GuestPrinter) {
        announce(GuestPrinter.announcement)
        addService(port: LinePrinterDaemon.port) { LinePrinterDaemon(printer) }
        addService(port: RawPrinterPort.port) { RawPrinterPort(printer) }
    }
}

/// Takes a job and answers whether it was printed.
typealias TakeJob = @Sendable (PrintJob, @escaping @Sendable (Bool) -> Void) -> Void

/// The guest at the other end of a connection. Everything about one happens on its queue.
private struct Line {
    var send: (@Sendable (Data) -> Void)?
    var close: (@Sendable () -> Void)?
}

public final class LinePrinterDaemon: GuestService, @unchecked Sendable {
    static let port: UInt16 = 515
    /// A guest that has not sent its job after this long never will. How long it then waits for the
    /// answer is up to the Mac: told no too early, it would send again what is being printed.
    static let patience: TimeInterval = 120
    /// Jobs that come in at the same time, over all connections.
    private static let slots = Slots(4)

    private let takeJob: TakeJob
    private let report: @Sendable () -> String
    private let queue = DispatchQueue(label: "MacXT.lpd")
    private var dialogue = LineDaemonDialogue(queues: ["lp", "ps", GuestPrinter.announcement.name, PrintDestination.traditionalQueue])
    private var line = Line()
    private var hasSlot = false, isPrinting = false
    private let patience: TimeInterval

    convenience init(_ printer: GuestPrinter) { self.init(report: { printer.report }, takeJob: printer.take) }

    init(patience: TimeInterval = LinePrinterDaemon.patience, report: @escaping @Sendable () -> String = { "" }, takeJob: @escaping TakeJob) {
        (self.patience, self.report, self.takeJob) = (patience, report, takeJob)
    }

    deinit { if hasSlot { Self.slots.giveBack() } }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync { line = Line(send: send, close: close) }
        queue.asyncAfter(deadline: .now() + patience) { [weak self] in
            if let self, !isPrinting { hangUp(saying: false) }
        }
    }

    public func received(_ data: Data) {
        queue.sync {
            let actions = dialogue.take(data) {
                hasSlot = Self.slots.take()
                return hasSlot
            }
            for action in actions {
                switch action {
                case let .reply(yes): line.send?(Data([yes ? 0 : 1]))
                case .report: line.send?(Data(report().utf8))
                case .hangUp: hangUp()
                case let .print(job):
                    isPrinting = true
                    takeJob(job) { [weak self] taken in self?.queue.async { [weak self] in self?.hangUp(saying: taken) } }
                }
            }
        }
    }

    public func drained() {}
    public func closed() { queue.sync { forget() } }

    private func hangUp(saying yes: Bool? = nil) {
        if let yes { line.send?(Data([yes ? 0 : 1])) }
        line.close?()
        forget()
    }

    private func forget() {
        line = Line()
        dialogue = LineDaemonDialogue(over: ())
        if hasSlot { Self.slots.giveBack() }
        hasSlot = false
    }
}

/// Whatever comes is the document, until a Control-D or the end of the connection.
public final class RawPrinterPort: GuestService, @unchecked Sendable {
    static let port: UInt16 = 9100

    private let takeJob: TakeJob
    private let queue = DispatchQueue(label: "MacXT.jetdirect")
    private var document = Data()
    private var line: Line? = Line()

    convenience init(_ printer: GuestPrinter) { self.init(takeJob: printer.take) }

    init(takeJob: @escaping TakeJob) { self.takeJob = takeJob }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync { line = Line(send: send, close: close) }
    }

    public func received(_ data: Data) {
        queue.sync {
            guard let line else { return }
            guard document.count + data.count <= PrintJob.maximumBytes else {
                document = Data()
                self.line = nil
                line.close?()
                return
            }
            document.append(data)
            if document.last == 0x04, printDocument() { line.send?(Data([0x04])) }
        }
    }

    public func drained() {}

    public func closed() {
        queue.sync {
            if line != nil { _ = printDocument() }
            line = nil
        }
    }

    private func printDocument() -> Bool {
        defer { document = Data() }
        guard let first = document.firstIndex(where: { $0 != 0x04 }), let last = document.lastIndex(where: { $0 != 0x04 }) else { return false }
        let body = document[first...last]
        guard PrintJob.isPostScript(body) else {
            NSLog("MacXT printing: discarded %d bytes that are not PostScript", body.count)
            return false
        }
        takeJob(PrintJob(data: body, title: PrintJob.untitled)) { _ in }
        return true
    }
}
