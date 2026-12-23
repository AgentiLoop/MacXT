// The printer NeXTSTEP sees: it takes jobs, sees to them one after the other, and remembers what
// became of them. From CLEANROOM_SPEC.md, 3.3.
// Manual: lp(1).

import Foundation
import os
import UserModeNetwork

public final class GuestPrinter: Sendable {
    /// What became of a job.
    enum Outcome: Equatable, Sendable {
        case waiting, printed(String), failed(String)

        var words: String {
            switch self {
            case .waiting: "being printed"
            case let .printed(place): place
            case let .failed(reason): "FAILED: " + reason
            }
        }
    }

    struct Entry: Sendable {
        let number: Int, name: String, bytes: Int, copies: Int
        var outcome = Outcome.waiting
    }

    private struct State {
        var destination: PrintDestination
        var entries: [Entry] = []
        var count = 0
    }

    /// How NeXTSTEP's NetInfo describes it: any colour printer that speaks PostScript.
    public static let announcement = NetworkPrinter(name: "Mac", note: "The Mac's printer, through MacXT", type: "NeXT Generic Color", queue: "lp")
    static let remembered = 10
    /// Jobs that may wait; the guest keeps and sends again what is turned away.
    private static let mostWaiting = 4

    private let state: OSAllocatedUnfairLock<State>
    private let slots = Slots(mostWaiting)
    private let queue = DispatchQueue(label: "MacXT printing", qos: .utility)
    private let pdf: @Sendable () -> PDFMaker?
    private let send: @Sendable (_ file: URL, _ queue: String, _ job: PrintJob, _ isPDF: Bool) throws -> Void
    private let speaksPostScript: @Sendable (String) -> Bool
    /// Told, on a queue of the printer's, of each job that failed.
    private let onFailure: @Sendable (String) -> Void

    public convenience init(_ destination: PrintDestination, onFailure: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(destination, onFailure: onFailure, pdf: { PDFMaker.installed },
                  speaksPostScript: { queue in MacPrinter.all().first { $0.queue == queue }?.speaksPostScript ?? true },
                  send: Self.lp)
    }

    init(_ destination: PrintDestination, onFailure: @escaping @Sendable (String) -> Void = { _ in }, pdf: @escaping @Sendable () -> PDFMaker?,
         speaksPostScript: @escaping @Sendable (String) -> Bool, send: @escaping @Sendable (URL, String, PrintJob, Bool) throws -> Void) {
        state = .init(initialState: State(destination: destination))
        (self.onFailure, self.pdf, self.speaksPostScript, self.send) = (onFailure, pdf, speaksPostScript, send)
    }

    /// Where the next job goes. One that is on its way goes where it was sent.
    public var destination: PrintDestination {
        get { state.withLock { $0.destination } }
        set { state.withLock { $0.destination = newValue } }
    }

    // MARK: Jobs

    /// Answers, later and on a queue of its own, whether the job is safe in the Mac's hands.
    func take(_ job: PrintJob, _ done: @escaping @Sendable (Bool) -> Void) {
        guard slots.take() else { return done(false) }
        let (number, destination) = state.withLock { state in
            state.count += 1
            state.entries.append(Entry(number: state.count, name: job.name, bytes: job.data.count, copies: job.copies))
            state.entries.removeFirst(max(0, state.entries.count - Self.remembered))
            return (state.count, state.destination)
        }
        queue.async { [self] in
            let outcome: Outcome
            do {
                outcome = .printed(try print(job, to: destination))
            } catch {
                outcome = .failed(error.localizedDescription)
                NSLog("MacXT printing failed: %@", error.localizedDescription)
                onFailure("\u{201C}\(job.name)\u{201D} was not printed: \(error.localizedDescription)")
            }
            state.withLock { state in
                if let index = state.entries.firstIndex(where: { $0.number == number }) { state.entries[index].outcome = outcome }
            }
            slots.giveBack()
            if case .printed = outcome { done(true) } else { done(false) }
        }
    }

    private func print(_ job: PrintJob, to destination: PrintDestination) throws -> String {
        let files = FileManager.default, workshop = files.temporaryDirectory.appending(path: "MacXT-print-" + UUID().uuidString)
        try files.createDirectory(at: workshop, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: workshop) }
        let document = workshop.appending(path: "job.ps"), page = workshop.appending(path: "job.pdf")
        try job.data.write(to: document)
        switch destination {
        case let .printer(name):
            if speaksPostScript(name) {
                try send(document, name, job, false)
            } else {
                guard let maker = pdf() else { throw PrintFailure("\(name) does not understand PostScript, and Ghostscript, which could turn it into PDF, is not installed") }
                try maker.convert(document, to: page)
                try send(page, name, job, true)
            }
            return "sent to " + name
        case let .folder(folder):
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            // A document Ghostscript cannot do anything with is worth keeping all the same.
            if let maker = pdf(), (try? maker.convert(document, to: page)) != nil {
                return "saved as " + (try Self.keep(page, in: folder, as: job.name, "pdf"))
            }
            return "saved as " + (try Self.keep(document, in: folder, as: job.name, "ps"))
        }
    }

    /// Moves `file` into the folder under a name that is free, and answers that.
    static func keep(_ file: URL, in folder: URL, as title: String, _ kind: String) throws -> String {
        var stem = String(title.map { $0 == "/" || $0 == ":" || $0.isNewline || $0.unicodeScalars.contains { $0.value < 32 } ? "-" : $0 }.prefix(80))
        while stem.hasPrefix(".") { stem.removeFirst() }
        stem = stem.trimmingCharacters(in: .whitespaces)
        for ending in [".ps", ".eps", ".pdf"] where stem.lowercased().hasSuffix(ending) { stem.removeLast(ending.count) }
        if stem.isEmpty { stem = PrintJob.untitled }
        for number in 1...9999 {
            let name = (number == 1 ? stem : "\(stem) \(number)") + "." + kind
            do {
                try FileManager.default.moveItem(at: file, to: folder.appending(path: name))     // never onto another file
                return name
            } catch CocoaError.fileWriteFileExists {}
        }
        throw PrintFailure("there are too many files called \(stem)")
    }

    // MARK: lp

    /// No shell: a title is one argument, whatever is in it.
    static func arguments(file: URL, queue: String, job: PrintJob, isPDF: Bool = false) -> [String] {
        ["-h", "localhost", "-d", queue] + (isPDF ? [] : ["-o", "raw"])
            + ["-o", "job-sheets=none", "-n", String(job.copies), "-t", job.title, "--", file.path]
    }

    private static let lp: @Sendable (URL, String, PrintJob, Bool) throws -> Void = { file, queue, job, isPDF in
        try Tool.run(URL(fileURLWithPath: "/usr/bin/lp"), arguments(file: file, queue: queue, job: job, isPDF: isPDF), patience: 30)
    }

    // MARK: What the guest is told

    /// The answer to `lpq`: where jobs go, and the last of them, the newest first.
    var report: String {
        let (destination, entries) = state.withLock { ($0.destination, $0.entries) }
        let place = switch destination {
        case let .printer(queue): "the Mac's printer " + queue
        case let .folder(folder): "the Mac's folder " + folder.path
        }
        let lines = entries.reversed().map { "\($0.number)  \($0.name) (\(($0.bytes + 1023) / 1024) KB\($0.copies > 1 ? ", \($0.copies) copies" : ""))  \($0.outcome.words)" }
        // The guest's terminal knows no more than ASCII.
        return (["MacXT prints to \(place)."] + (lines.isEmpty ? ["Nothing has been printed yet."] : lines)).joined(separator: "\n")
            .map { $0.isASCII ? String($0) : "?" }.joined() + "\n"
    }
}
