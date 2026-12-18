// Clean-room guest print services (LPD on 515, JetDirect on 9100) that pass PostScript to the
// host's CUPS queue unchanged, written from CLEANROOM_SPEC.md only.
// Manual: RFC 1179 (the line printer daemon protocol). Raw printing on port 9100 is a
//   convention with no manual; it and what MacXT adds are in the specification ([compat]).

import Foundation
import UserModeNetwork

struct PostScriptJob: Sendable {
    let data: Data
    let title: String
    let copies: Int
}

/// A fixed number of tokens handed out without ever blocking.
private final class TokenPool: @unchecked Sendable {
    private let lock = NSLock()
    private var available: Int

    init(_ size: Int) { available = size }

    func acquire() -> Bool {
        lock.withLock {
            guard available > 0 else { return false }
            available -= 1
            return true
        }
    }

    func release() { lock.withLock { available += 1 } }
}

/// Concurrent LPD receive-jobs.
private let receiveTokens = TokenPool(4)
/// Concurrent `lp` runs.
private let submitTokens = TokenPool(4)

private let defaultTitle = "NeXT PostScript"

private func isPostScript<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8 {
    bytes.starts(with: [0x25, 0x21])     // "%!"
}

// MARK: - LPD

public final class PostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 515
    static let printer = "HP_Color_Laser_PS"
    static let maximumJobBytes = 33_554_432
    typealias Submit = @Sendable (PostScriptJob, @escaping @Sendable (Bool) -> Void) -> Void

    private static let queueNames: Set<String> = ["lp", "ps", printer]
    private static let maximumLine = 1024
    private static let abandonAfter: TimeInterval = 120
    private static let statusText = "MacXT forwards PostScript to \(printer). Check the macOS print queue for job status.\n"
    private static let nameCharacters = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._".utf8)

    private enum FileKind {
        case control, data
        var sizeLimit: Int { self == .control ? 65_536 : PostScriptPrintService.maximumJobBytes }
    }

    /// Queue-confined reference storage keeps appends unique while the phase holds the upload.
    private final class Upload {
        let kind: FileKind
        let name: String
        var remaining: Int
        var bytes = Data()

        init(kind: FileKind, name: String, remaining: Int) {
            self.kind = kind
            self.name = name
            self.remaining = remaining
        }
    }

    private enum Phase {
        case command, header, body(Upload), submitting, finished
    }

    private let submit: Submit
    private let queue = DispatchQueue(label: "MacXT.lpd")
    private var phase = Phase.command
    private var line: [UInt8] = []
    private var controlFile: Data?
    private var dataFile: (name: String, bytes: Data)?
    private var holdsToken = false
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?

    public convenience init() { self.init(submit: HostPostScriptPrinter.submit) }

    init(submit: @escaping Submit) { self.submit = submit }

    deinit { if holdsToken { receiveTokens.release() } }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync {
            self.send = send
            self.close = close
        }
        queue.asyncAfter(deadline: .now() + Self.abandonAfter) { [weak self] in
            guard let self, !self.isFinished else { return }
            self.finish(false)
        }
    }

    public func received(_ data: Data) {
        queue.sync { consume(data) }
    }

    public func drained() {}

    public func closed() {
        queue.sync {
            phase = .finished
            discardEverything()
        }
    }

    private var isFinished: Bool {
        if case .finished = phase { return true }
        return false
    }

    // MARK: Byte stream

    private func consume(_ data: Data) {
        var index = data.startIndex
        while index < data.endIndex {
            switch phase {
            case .submitting, .finished:
                return
            case .command, .header:
                let byte = data[index]
                index += 1
                if byte == 0x0A {
                    let complete = line
                    line.removeAll()
                    handleLine(complete)
                } else if line.count >= Self.maximumLine {
                    finish(false)
                } else {
                    line.append(byte)
                }
            case .body(let upload) where upload.remaining > 0:
                let end = min(data.endIndex, index + upload.remaining)
                upload.bytes.append(data[index..<end])
                upload.remaining -= end - index
                index = end
            case .body(let upload):
                let terminator = data[index]
                index += 1
                fileArrived(upload, terminator: terminator)
            }
        }
    }

    private func fileArrived(_ upload: Upload, terminator: UInt8) {
        guard terminator == 0 else { return finish(false) }
        switch upload.kind {
        case .control:
            controlFile = upload.bytes
        case .data:
            let body = upload.bytes
            let afterEOT = body.first == 0x04 ? body.dropFirst() : body[...]
            guard isPostScript(afterEOT) else { return finish(false) }
            dataFile = (upload.name, body)
        }
        phase = .header
        if controlFile != nil && dataFile != nil { completeJob() } else { reply(true) }
    }

    // MARK: Lines

    private func handleLine(_ bytes: [UInt8]) {
        guard let code = bytes.first else { return finish(false) }
        let rest = bytes.dropFirst()
        guard rest.allSatisfy({ $0 < 0x80 }) else { return finish(false) }
        let text = String(decoding: rest, as: UTF8.self)
        if case .command = phase { command(code, text) } else { subcommand(code, text) }
    }

    private func command(_ code: UInt8, _ text: String) {
        let fields = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let queueName = fields.first, Self.queueNames.contains(String(queueName)) else { return finish(false) }
        switch code {
        case 1:
            finish(true)
        case 2:
            guard fields.count == 1, receiveTokens.acquire() else { return finish(false) }
            holdsToken = true
            phase = .header
            reply(true)
        case 3, 4:
            send?(Data(Self.statusText.utf8))
            finish(nil)
        default:
            finish(false)
        }
    }

    private func subcommand(_ code: UInt8, _ text: String) {
        switch code {
        case 1 where text.isEmpty:
            controlFile = nil
            dataFile = nil
            reply(true)
        case 2, 3:
            let kind: FileKind = code == 2 ? .control : .data
            guard let upload = announcedFile(kind, text) else { return finish(false) }
            phase = .body(upload)
            reply(true)
        default:
            finish(false)
        }
    }

    private func announcedFile(_ kind: FileKind, _ text: String) -> Upload? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let count = parts[0], name = String(parts[1])
        guard !count.isEmpty, count.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let size = Int(count), size > 0, size <= kind.sizeLimit else { return nil }
        guard (1...255).contains(name.utf8.count), name.utf8.allSatisfy(Self.nameCharacters.contains),
              name != ".", name != ".." else { return nil }
        let already = kind == .control ? controlFile != nil : dataFile != nil
        guard !already else { return nil }
        return Upload(kind: kind, name: name, remaining: size)
    }

    // MARK: Job

    private func completeJob() {
        guard let control = controlFile, let (dataName, document) = dataFile,
              control.last == 0x0A, control.allSatisfy({ $0 < 0x80 }) else { return finish(false) }

        var title = defaultTitle, copies = 0, hasHost = false, hasUser = false
        for entry in control.split(separator: 0x0A) {
            guard entry.allSatisfy({ (32...126).contains($0) }) else { return finish(false) }
            let letter = Character(UnicodeScalar(entry[entry.startIndex]))
            let value = String(decoding: entry.dropFirst(), as: UTF8.self)
            switch letter {
            case "H": hasHost = hasHost || !value.isEmpty
            case "P": hasUser = hasUser || !value.isEmpty
            case "J": title = String(value.prefix(99))
            case "a"..."z":
                guard "flo".contains(letter), value == dataName else { return finish(false) }
                copies += 1
            default: break
            }
        }
        guard hasHost, hasUser, (1...99).contains(copies) else { return finish(false) }

        phase = .submitting
        controlFile = nil
        dataFile = nil
        submit(PostScriptJob(data: document, title: title, copies: copies)) { [weak self] accepted in
            guard let self else { return }
            self.queue.async {
                if case .submitting = self.phase { self.finish(accepted) }
            }
        }
    }

    // MARK: Replies

    private func reply(_ ok: Bool) { send?(Data([ok ? 0 : 1])) }

    /// Ends the connection once; `result` nil sends no reply byte.
    private func finish(_ result: Bool?) {
        guard !isFinished else { return }
        phase = .finished
        if let result { reply(result) }
        close?()
        discardEverything()
    }

    private func discardEverything() {
        line.removeAll()
        controlFile = nil
        dataFile = nil
        send = nil
        close = nil
        if holdsToken {
            holdsToken = false
            receiveTokens.release()
        }
    }
}

// MARK: - JetDirect

public final class RawPostScriptPrintService: GuestService, @unchecked Sendable {
    public static let port: UInt16 = 9100

    private let submit: PostScriptPrintService.Submit
    private let queue = DispatchQueue(label: "MacXT.jetdirect")
    private var pending = Data()
    private var failed = false
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?

    public convenience init() { self.init(submit: HostPostScriptPrinter.submit) }

    init(submit: @escaping PostScriptPrintService.Submit) { self.submit = submit }

    public func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        queue.sync {
            self.send = send
            self.close = close
        }
    }

    public func received(_ data: Data) {
        queue.sync {
            guard !failed else { return }
            guard pending.count + data.count <= PostScriptPrintService.maximumJobBytes else {
                failed = true
                pending = Data()
                close?()
                return
            }
            pending.append(data)
            if pending.last == 0x04 && flush() { send?(Data([0x04])) }
        }
    }

    public func drained() {}

    public func closed() {
        queue.sync {
            if !failed { _ = flush() }
            failed = true
            send = nil
            close = nil
        }
    }

    /// Submits what has arrived if it is PostScript; the buffer is emptied either way.
    private func flush() -> Bool {
        // Trimmed in place: a job of up to 32 MiB is not copied to an array and back.
        let bytes = pending
        pending = Data()
        guard let first = bytes.firstIndex(where: { $0 != 0x04 }),
              let last = bytes.lastIndex(where: { $0 != 0x04 }) else { return false }
        let body = bytes[first...last]
        guard isPostScript(body) else {
            NSLog("MacXT JetDirect: discarded %d bytes that are not PostScript", body.count)
            return false
        }
        submit(PostScriptJob(data: body, title: defaultTitle, copies: 1)) { _ in }
        return true
    }
}

// MARK: - Host

enum HostPostScriptPrinter {
    private static let lp = URL(fileURLWithPath: "/usr/bin/lp")
    private static let patience: TimeInterval = 30
    private static let grace: TimeInterval = 2

    static func arguments(file: URL, job: PostScriptJob) -> [String] {
        ["-h", "localhost", "-d", PostScriptPrintService.printer,
         "-o", "raw", "-o", "job-sheets=none",
         "-n", String(job.copies), "-t", job.title, "--", file.path]
    }

    static func submit(_ job: PostScriptJob, completion: @escaping @Sendable (Bool) -> Void) {
        guard submitTokens.acquire() else { return completion(false) }
        DispatchQueue.global(qos: .utility).async {
            defer { submitTokens.release() }
            completion(run(job))
        }
    }

    private static func run(_ job: PostScriptJob) -> Bool {
        let files = FileManager.default
        do {
            let folder = files.temporaryDirectory.appendingPathComponent("MacXT-print-" + UUID().uuidString)
            try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: folder) }
            let file = folder.appendingPathComponent("job.ps")
            try job.data.write(to: file)

            let process = Process()
            process.executableURL = lp
            process.arguments = arguments(file: file, job: job)
            process.standardInput = FileHandle.nullDevice
            let exited = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }
            try process.run()

            guard exited.wait(timeout: .now() + patience) == .success else {
                process.terminate()
                if exited.wait(timeout: .now() + grace) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                    exited.wait()
                }
                NSLog("MacXT PostScript submission timed out; check the host queue before retrying")
                return false
            }
            let accepted = process.terminationReason == .exit && process.terminationStatus == 0
            if !accepted { NSLog("MacXT PostScript submission failed: %d", process.terminationStatus) }
            return accepted
        } catch {
            NSLog("MacXT PostScript submission failed: %@", String(describing: error))
            return false
        }
    }
}
