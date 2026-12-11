import Foundation
import UserModeNetwork

struct PostScriptJob: Sendable {
    let data: Data
    let title: String
    let copies: Int
}

/// RFC 1179 receive-job subset on the private guest gateway, not a host listener.
public final class PostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 515
    static let printer = "HP_Color_Laser_PS"
    static let maximumJobBytes = 32 * 1024 * 1024
    private static let slots = DispatchSemaphore(value: 4)
    typealias Submit = @Sendable (PostScriptJob, @escaping @Sendable (Bool) -> Void) -> Void

    private enum State { case command, header, body, submitting, finished }
    private let queue = DispatchQueue(label: "MacXT PostScript receiver")
    private let submit: Submit
    private var state = State.command
    private var line = Data(), body = Data()
    private var remaining = 0
    private var controlBody = false
    private var filename = ""
    private var control: Data?, document: Data?
    private var documentName = ""
    private var ownsSlot = false
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?

    public convenience init() { self.init(submit: HostPostScriptPrinter.submit) }
    init(submit: @escaping Submit) { self.submit = submit }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync {
            self.send = send
            self.close = close
        }
        // Bound abandoned transfers, including connections that never send a command.
        queue.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.state != .finished else { return }
            self.finish(success: false)
        }
    }

    public func received(_ data: Data) {
        queue.sync {
            var cursor = data.startIndex
            while cursor < data.endIndex {
                switch state {
                case .finished, .submitting: return
                case .command, .header:
                    let byte = data[cursor]
                    cursor += 1
                    if byte == 10 {
                        let command = line
                        line = Data()
                        handle(command)
                    } else {
                        guard line.count < 1024 else { return finish(success: false) }
                        line.append(byte)
                    }
                case .body:
                    if remaining > 0 {
                        let count = min(remaining, data.endIndex - cursor)
                        body.append(data[cursor..<(cursor + count)])
                        remaining -= count
                        cursor += count
                    } else {
                        let terminator = data[cursor]
                        cursor += 1
                        guard terminator == 0 else { return finish(success: false) }
                        if controlBody { control = body } else {
                            guard body.starts(with: [0x25, 0x21]) || body.starts(with: [4, 0x25, 0x21]) else {
                                return finish(success: false)
                            }
                            document = body
                            documentName = filename
                        }
                        body = Data()
                        state = .header
                        if control != nil && document != nil { completeJob() }
                        else { send?(Data([0])) }
                    }
                }
            }
        }
    }

    private func handle(_ bytes: Data) {
        guard let code = bytes.first,
              let text = String(data: bytes.dropFirst(), encoding: .ascii) else { return finish(success: false) }
        if state == .command {
            let fields = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let name = fields.first, ["lp", "ps", Self.printer].contains(String(name)) else {
                return finish(success: false)
            }
            switch code {
            case 1: finish(success: true)
            case 2:
                guard fields.count == 1, Self.slots.wait(timeout: .now()) == .success else {
                    return finish(success: false)
                }
                ownsSlot = true
                state = .header
                send?(Data([0]))
            case 3, 4:
                send?(Data("MacXT forwards PostScript to HP_Color_Laser_PS. Check the macOS print queue for job status.\n".utf8))
                finish()
            default: finish(success: false)
            }
            return
        }
        if code == 1 && text.isEmpty {
            control = nil
            document = nil
            documentName = ""
            send?(Data([0]))
            return
        }
        let fields = text.split(separator: " ", omittingEmptySubsequences: false)
        guard (code == 2 || code == 3), fields.count == 2,
              !fields[0].isEmpty, fields[0].utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(fields[0]), count > 0,
              count <= (code == 2 ? 64 * 1024 : Self.maximumJobBytes),
              Self.validFilename(fields[1]),
              code == 2 ? control == nil : document == nil else { return finish(success: false) }
        controlBody = code == 2
        filename = String(fields[1])
        remaining = count
        body = Data()
        state = .body
        send?(Data([0]))
    }

    private static func validFilename(_ name: Substring) -> Bool {
        !name.isEmpty && name.count <= 255 && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } && name != "." && name != ".."
    }

    private func completeJob() {
        guard let control, let document, control.last == 10,
              let text = String(data: control, encoding: .ascii) else { return finish(success: false) }
        var copies = 0, title = "NeXT PostScript", host = false, user = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) where !line.isEmpty {
            guard line.utf8.allSatisfy({ (32...126).contains($0) }), let code = line.utf8.first else {
                return finish(success: false)
            }
            let value = line.dropFirst()
            switch code {
            case 72: host = !value.isEmpty
            case 80: user = !value.isEmpty
            case 74: title = String(value.prefix(99))
            case 97...122:
                // BSD clients use f/l for already formatted PS as well as the explicit o format.
                guard [102, 108, 111].contains(code), value == documentName else { return finish(success: false) }
                copies += 1
            default: break // Metadata is never interpreted as host paths, options, or commands.
            }
        }
        guard host, user, (1...99).contains(copies) else { return finish(success: false) }
        state = .submitting
        self.control = nil
        self.document = nil
        // Delay the last file ACK until CUPS accepts the job, not until TCP EOF.
        submit(PostScriptJob(data: document, title: title, copies: copies)) { [weak self] accepted in
            guard let self else { return }
            self.queue.async {
                guard self.state == .submitting else { return }
                self.finish(success: accepted)
            }
        }
    }

    private func finish(success: Bool? = nil) {
        guard state != .finished else { return }
        state = .finished
        if let success { send?(Data([success ? 0 : 1])) }
        close?()
        clear()
    }

    private func clear() {
        line = Data(); body = Data(); control = nil; document = nil
        send = nil; close = nil
        if ownsSlot { ownsSlot = false; Self.slots.signal() }
    }

    public func drained() {}
    public func closed() { queue.sync { state = .finished; clear() } }
    deinit { if ownsSlot { Self.slots.signal() } }
}

/// HP JetDirect (raw socket, port 9100): the stream is the PostScript job. A job ends at a
/// Control-D, which is answered with one, or when the guest closes the connection.
public final class RawPostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 9100
    private let queue = DispatchQueue(label: "MacXT JetDirect receiver")
    private let submit: PostScriptPrintService.Submit
    private var job = Data()
    private var failed = false
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?

    public convenience init() { self.init(submit: HostPostScriptPrinter.submit) }
    init(submit: @escaping PostScriptPrintService.Submit) { self.submit = submit }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync { self.send = send; self.close = close }
    }

    public func received(_ data: Data) {
        queue.sync {
            guard !failed else { return }
            guard job.count + data.count <= PostScriptPrintService.maximumJobBytes else {
                failed = true
                job = Data()
                close?()
                return
            }
            job.append(data)
            if job.last == 4, flush() { send?(Data([4])) }
        }
    }

    /// Submits what has arrived if it is PostScript; true if it was.
    private func flush() -> Bool {
        var body = job[...]
        job = Data()
        while body.first == 4 { body = body.dropFirst() }
        while body.last == 4 { body = body.dropLast() }
        guard body.starts(with: [0x25, 0x21]) else {
            if !body.isEmpty { NSLog("MacXT JetDirect: discarded %d bytes that are not PostScript", body.count) }
            return false
        }
        submit(PostScriptJob(data: Data(body), title: "NeXT PostScript", copies: 1)) { _ in }
        return true
    }

    public func drained() {}
    public func closed() {
        queue.sync {
            if !failed { _ = flush() }
            failed = true
            send = nil; close = nil
        }
    }
}

/// Runs outside the network queue. No shell and no guest-controlled host paths.
enum HostPostScriptPrinter {
    private static let slots = DispatchSemaphore(value: 4)

    static func arguments(file: URL, job: PostScriptJob) -> [String] {
        ["-h", "localhost", "-d", PostScriptPrintService.printer, "-o", "raw", "-o", "job-sheets=none",
         "-n", String(job.copies), "-t", job.title, "--", file.path]
    }

    static func submit(_ job: PostScriptJob, completion: @escaping @Sendable (Bool) -> Void) {
        guard slots.wait(timeout: .now()) == .success else { completion(false); return }
        DispatchQueue.global(qos: .utility).async {
            defer { slots.signal() }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-print-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: directory) }
                let file = directory.appendingPathComponent("job.ps")
                try job.data.write(to: file)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/lp")
                process.arguments = arguments(file: file, job: job)
                process.standardInput = FileHandle.nullDevice
                // Inherit stdout/stderr so CUPS job IDs and submission errors reach the app log.
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                try process.run()
                if exited.wait(timeout: .now() + 30) == .timedOut {
                    process.terminate()
                    if exited.wait(timeout: .now() + 2) == .timedOut {
                        kill(process.processIdentifier, SIGKILL)
                        process.waitUntilExit()
                    }
                    NSLog("MacXT PostScript submission timed out; check the host queue before retrying")
                    completion(false)
                } else {
                    let accepted = process.terminationReason == .exit && process.terminationStatus == 0
                    if !accepted { NSLog("MacXT PostScript submission failed: %d", process.terminationStatus) }
                    completion(accepted)
                }
            } catch {
                NSLog("MacXT PostScript submission failed: %@", String(describing: error))
                completion(false)
            }
        }
    }
}
