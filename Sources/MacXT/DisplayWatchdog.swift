import Foundation
import EmulatorDisplay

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
