// Clean-room per-process diagnostic log with sample captures and the main-thread hang
// detector, written from CLEANROOM_SPEC.md (6.9) only.

import Foundation
import EmulatorDisplay

/// Where this process keeps its diagnostics: one log and up to ten thread samples.
private struct LogFolder {
    let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/MacXT", isDirectory: true)
    let pid = ProcessInfo.processInfo.processIdentifier

    var log: URL { url.appendingPathComponent("MacXT-\(pid).log") }
    func sample(_ n: Int) -> URL { url.appendingPathComponent("MacXT-\(pid)-sample-\(n).txt") }
    func make() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
}

/// Timestamped lines appended to the process log, safe from any thread, plus `sample` captures.
final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()
    static let sampleLimit = 10

    private let folder = LogFolder()
    private let gate = NSLock()
    private var file: FileHandle?
    private var taken = 0
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private init() {}

    func write(_ text: String) {
        gate.lock()
        defer { gate.unlock() }
        let line = clock.string(from: Date()) + "  " + text + "\n"
        try? openedFile()?.write(contentsOf: Data(line.utf8))
    }

    private func openedFile() -> FileHandle? {
        if let file { return file }
        folder.make()
        let path = folder.log.path
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        file = try? FileHandle(forWritingTo: folder.log)
        _ = try? file?.seekToEnd()
        return file
    }

    /// Starts a two-second `sample` of this process in the background and returns the file it
    /// will land in (or why none was started).
    func sample() -> String {
        gate.lock()
        taken += 1
        let n = taken
        gate.unlock()
        if n > Self.sampleLimit { return "none (ten were taken already)" }
        let target = folder.sample(n)
        folder.make()
        let pid = folder.pid
        DispatchQueue.global(qos: .utility).async { [self] in
            if let problem = Self.runSampler(pid: pid, into: target) {
                write("Sample \(n) was not taken: \(problem)")
            }
        }
        return target.path
    }

    /// nil when the sample file exists afterwards; otherwise a description of the failure.
    private static func runSampler(pid: Int32, into target: URL) -> String? {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        tool.arguments = [String(pid), "2", "-file", target.path]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        do {
            try tool.run()
        } catch {
            return "\(error)"
        }
        tool.waitUntilExit()
        let ok = tool.terminationStatus == 0 && FileManager.default.fileExists(atPath: target.path)
        return ok ? nil : "sample ended with status \(tool.terminationStatus)"
    }
}

/// A background heartbeat that pings the main queue once a second and logs when it stops
/// answering and when it comes back.
final class MainThreadWatch: @unchecked Sendable {
    static let shared = MainThreadWatch()

    private let queue = DispatchQueue(label: "MacXT main thread watch", qos: .utility)
    private lazy var timer = DispatchSource.makeTimerSource(queue: queue)
    private let gate = NSLock()
    private var pulse = MainThreadPulse()
    private var running = false

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    func start() {
        gate.lock()
        let first = !running
        running = true
        gate.unlock()
        guard first else { return }
        timer.schedule(deadline: .now() + 1, repeating: 1.0)
        timer.setEventHandler { [self] in beat() }
        timer.resume()
    }

    private func locked<T>(_ body: (inout MainThreadPulse) -> T) -> T {
        gate.lock()
        defer { gate.unlock() }
        return body(&pulse)
    }

    private func beat() {
        let step = locked { $0.tick(now: Self.now) }
        if case .silent(let waited) = step {
            let message = String(format: "Main thread: no answer for %.0f s; the window, its picture and the watch of it"
                                 + " stand still meanwhile\n  sample: %@", waited, DiagnosticLog.shared.sample())
            DiagnosticLog.shared.write(message)
        } else if step == .ask {
            DispatchQueue.main.async { [self] in
                if let gap = locked({ $0.answered(now: Self.now) }) {
                    DiagnosticLog.shared.write(String(format: "Main thread: answers again after %.0f s", gap))
                }
            }
        }
    }
}
