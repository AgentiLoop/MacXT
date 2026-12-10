import Foundation

/// How often each step of drawing a frame was taken (`MetalDisplay.draw`). In a report of
/// a picture that stands still, the step that no longer counts up is where drawing stops.
struct DrawingStages: Equatable {
    var draws = 0
    var gateClosed = 0
    var noDrawable = 0
    var noPass = 0
    var failed = 0
    var committed = 0
    // Counted by `FrameGate`: frames Metal reported finished, those of them with an
    // error, and frames no longer waited for.
    var finished = 0
    var errors = 0
    var givenUp = 0
    var lastError: String?

    var description: String {
        "draw called \(draws) | last frame still out \(gateClosed) | no drawable \(noDrawable) | no render pass \(noPass)"
            + " | setup failed \(failed) | committed \(committed) | finished \(finished) | finished with an error \(errors)"
            + " | given up \(givenUp)" + (lastError.map { " | last error: \($0)" } ?? "")
    }
}

/// Decides when a picture that stands still is worth a report. Asked once a second by a
/// timer that does not depend on drawing, with `behind` true while the machine has a
/// picture to show and no frame was presented since the last time.
struct DisplayWatchdog {
    enum Event: Equatable {
        /// Nothing was presented for `patience` seconds with the window in sight.
        case frozen
        /// The same with the window out of sight or its display asleep.
        case unseen
        /// Pictures are presented again, so many seconds after the first was not.
        case recovered(after: Double)
    }

    static let patience = 5.0
    private var behindSince: Double?
    private var stateSince = 0.0
    private var inSight = false
    // Told of the state it is in now, and of any since it fell behind.
    private var told = false
    private var toldAny = false

    mutating func check(behind: Bool, inSight: Bool, now: Double) -> Event? {
        guard behind else {
            defer { behindSince = nil; toldAny = false }
            if let behindSince, toldAny { return .recovered(after: now - behindSince) }
            return nil
        }
        if behindSince == nil || inSight != self.inSight {
            if behindSince == nil { behindSince = now }
            self.inSight = inSight
            stateSince = now
            told = false
            return nil
        }
        guard !told, now - stateSince >= Self.patience else { return nil }
        told = true
        toldAny = true
        return inSight ? .frozen : .unseen
    }
}

/// Decides when a main thread that does not answer is worth a report: asked once a
/// second from another thread, it is silent when one question waited `patience` seconds.
struct MainThreadPulse {
    enum Step: Equatable { case ask, wait, silent(Double) }
    private var asked: Double?
    private var told = false

    mutating func tick(now: Double) -> Step {
        guard let asked else { self.asked = now; return .ask }
        guard !told, now - asked >= DisplayWatchdog.patience else { return .wait }
        told = true
        return .silent(now - asked)
    }

    /// The main thread answered. The result is how long that took, if it was reported.
    mutating func answered(now: Double) -> Double? {
        defer { asked = nil; told = false }
        return told ? asked.map { now - $0 } : nil
    }
}

/// ~/Library/Logs/MacXT/MacXT-<process ID>.log, written from any thread, and the
/// samples of this process that go with it.
final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()

    private let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/MacXT", isDirectory: true)
    private let process = ProcessInfo.processInfo.processIdentifier
    private let lock = NSLock()
    private var handle: FileHandle?
    private var samples = 0
    private let stamp = DateFormatter()

    private init() { stamp.dateFormat = "yyyy-MM-dd HH:mm:ss" }

    func write(_ text: String) {
        lock.withLock {
            if handle == nil {
                let url = directory.appendingPathComponent("MacXT-\(process).log")
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
            }
            try? handle?.write(contentsOf: Data("\(stamp.string(from: Date()))  \(text)\n".utf8))
        }
    }

    /// Has `sample` record for two seconds what every thread of this process does, in a
    /// file next to the log. The result is what to say of it in the log; the file is
    /// complete some seconds later. Ten samples at most, so that a picture that stands
    /// still again and again does not fill the disk.
    func sample() -> String {
        let number: Int = lock.withLock { samples += 1; return samples }
        guard number <= 10 else { return "none (ten were taken already)" }
        let url = directory.appendingPathComponent("MacXT-\(process)-sample-\(number).txt")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let arguments = ["\(process)", "2", "-file", url.path]
        DispatchQueue.global(qos: .utility).async { [self] in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            task.arguments = arguments
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus != 0 || !FileManager.default.fileExists(atPath: url.path) {
                    write("Sample \(number) was not taken: sample ended with status \(task.terminationStatus)")
                }
            } catch {
                write("Sample \(number) was not taken: \(error)")
            }
        }
        return url.path
    }
}

/// Notices a main thread that no longer answers, from a thread of its own: the watch of
/// the picture (`EmulatorSession.watch`) runs on the main thread and is silent with it.
final class MainThreadWatch: @unchecked Sendable {
    static let shared = MainThreadWatch()

    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "MacXT main thread watch", qos: .utility))
    private let lock = NSLock()
    private var pulse = MainThreadPulse()
    private var started = false

    func start() {
        guard lock.withLock({ let first = !started; started = true; return first }) else { return }
        timer.schedule(deadline: .now() + 1, repeating: 1.0)
        timer.setEventHandler { [self] in
            switch lock.withLock({ pulse.tick(now: ProcessInfo.processInfo.systemUptime) }) {
            case .ask:
                DispatchQueue.main.async { [self] in
                    guard let after = lock.withLock({ pulse.answered(now: ProcessInfo.processInfo.systemUptime) }) else { return }
                    DiagnosticLog.shared.write(String(format: "Main thread: answers again after %.0f s", after))
                }
            case .silent(let waited):
                DiagnosticLog.shared.write(String(format: "Main thread: no answer for %.0f s; the window, its picture and the watch of it"
                    + " stand still meanwhile\n  sample: %@", waited, DiagnosticLog.shared.sample()))
            case .wait:
                break
            }
        }
        timer.resume()
    }
}
