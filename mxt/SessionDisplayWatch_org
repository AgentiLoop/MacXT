import EmulatorDisplay
import AppKit

/// Machine > Show Display: which of the machine's screens the window shows, when it
/// has a NeXTdimension board and so two of them. Automatic follows the one that
/// was drawn on last: the boot console on the MegaPixel Display, then the board's.
enum SessionScreen: String, CaseIterable, Identifiable {
    case automatic = "Automatic", main = "MegaPixel Display", dimension = "NeXTdimension"
    var id: String { rawValue }
}

@MainActor
struct SessionDisplayWatch {
    // The watch of the picture (`watch`): the drawing steps counted at each of the last
    // seconds, what was last seen of the machine's pictures and of the frames, and when.
    private var watchdog = DisplayWatchdog()
    private var stagesBefore: [(time: Double, stages: DrawingStages)] = []
    private var watchedFrame = -1
    private var watchedFrameAt = 0.0
    private var watchedCommitted = 0

    /// Called once a second by a timer of its own, whether or not anything is drawn: the
    /// status line and the toolbar's notices come from `refresh`, which the drawing calls,
    /// and say nothing once it stops. What it finds goes to the log file whether or not
    /// Log Status is on: frames Metal lost or refused, and a picture of the machine that
    /// waits to be shown while no frame is presented (`DisplayWatchdog`), with the drawing
    /// steps counted now and some seconds before and, if the window is in sight, a sample
    /// of what every thread does.
    mutating func watch(renderer: MetalDisplay?, emulator: Emulator?, view: GuestView?, shownFrame: Int, running: Bool) {
        guard let renderer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let stages = renderer.stages
        if let last = stagesBefore.last?.stages {
            if stages.givenUp != last.givenUp {
                record("Display: \(stages.givenUp) frame(s) not reported finished within a second; drawing goes on without them")
            }
            if stages.errors != last.errors {
                record("Display: Metal reported \(stages.errors) frame(s) finished with an error, the last: \(stages.lastError ?? "none")")
            }
        }
        stagesBefore.append((now, stages))
        if stagesBefore.count > Int(DisplayWatchdog.patience) + 1 { stagesBefore.removeFirst() }
        guard let emulator else { return }
        let snapshot = emulator.latest()
        if snapshot.frame != watchedFrame {
            watchedFrame = snapshot.frame
            watchedFrameAt = now
        }
        // Behind: there is a picture to show and no frame went out in the last second.
        let behind = (snapshot.frame != shownFrame || renderer.hasUnshownPicture) && stages.committed == watchedCommitted
        watchedCommitted = stages.committed
        let (inSight, viewState) = viewState(view)
        switch watchdog.check(behind: behind, inSight: inSight, now: now) {
        case .recovered(let after):
            record(String(format: "Display: pictures are shown again, %.0f s after the first one was not", after))
        case let event?:
            let frozen = event == .frozen
            var lines = [frozen
                ? "Display: THE PICTURE STANDS STILL. The machine has a picture that no frame has shown for \(Int(DisplayWatchdog.patience)) s, with the window in sight."
                : "Display: no frame shown for \(Int(DisplayWatchdog.patience)) s while the window is out of sight or its display asleep; the machine has a picture waiting."]
            if let first = stagesBefore.first {
                lines.append(String(format: "  %.0f s before: %@", now - first.time, first.stages.description))
            }
            lines.append("  now: \(stages.description)")
            lines.append("  view: \(viewState)")
            lines.append(String(format: "  machine: %@, picture %d published %.0f s ago, picture %d handed to the display%@",
                                snapshot.failure.map { "halted (\($0))" } ?? (running ? "running" : "paused"),
                                snapshot.frame, now - watchedFrameAt, shownFrame,
                                renderer.hasUnshownPicture ? " and not shown" : ""))
            if frozen { lines.append("  sample: \(DiagnosticLog.shared.sample())") }
            record(lines.joined(separator: "\n"))
        case nil:
            break
        }
    }

    /// Whether the window can be seen, and what there is to say of the view for a report.
    private func viewState(_ view: GuestView?) -> (inSight: Bool, text: String) {
        guard let view else { return (false, "none") }
        guard let window = view.window else { return (false, "in no window, paused \(view.isPaused)") }
        let display = (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let asleep = display.map { CGDisplayIsAsleep($0) != 0 }
        let occluded = !window.occlusionState.contains(.visible)
        let text = "paused \(view.isPaused), window visible \(window.isVisible), occluded \(occluded), miniaturized \(window.isMiniaturized)"
            + ", display \(window.screen?.localizedName ?? "none")\(display.map { " (\($0))" } ?? "")"
            + ", display asleep \(asleep.map(String.init) ?? "unknown")"
            + ", drawable \(Int(view.drawableSize.width)) x \(Int(view.drawableSize.height))"
        return (window.isVisible && !occluded && !window.isMiniaturized && asleep == false, text)
    }

    private func record(_ line: String) { DiagnosticLog.shared.write(line) }
}
