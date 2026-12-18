// Clean-room Show Display screen choice and the once-a-second watch for lost frames and a
// frozen picture, written from CLEANROOM_SPEC.md (6.9) only.

import AppKit
import EmulatorDisplay

/// Which screen the window shows on a machine with a NeXTdimension board.
enum SessionScreen: String, CaseIterable, Identifiable {
    case automatic = "Automatic"
    case main = "MegaPixel Display"
    case dimension = "NeXTdimension"

    var id: String { rawValue }
}

/// Once-a-second health check of the picture pipeline; findings go to `DiagnosticLog`.
@MainActor
struct SessionDisplayWatch {
    private typealias Stamped = (time: Double, stages: DrawingStages)

    /// What has been seen of the machine's pictures between two checks.
    private struct PictureTrack {
        var frame = -1
        var since = 0.0
        var committed = 0

        mutating func note(frame newFrame: Int, at now: Double) {
            guard newFrame != frame else { return }
            frame = newFrame
            since = now
        }
    }

    /// The view as seen for the report, and whether it can be seen at all.
    private struct Sighting {
        var visible = false
        var summary = "none"

        @MainActor init(_ view: GuestView?) {
            guard let view else { return }
            guard let window = view.window else {
                summary = "in no window, paused \(view.isPaused)"
                return
            }
            let screen = window.screen
            let number = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let sleeping: Bool? = number.map { CGDisplayIsAsleep($0) != 0 }
            let hidden = !window.occlusionState.contains(.visible)
            var parts = ["paused \(view.isPaused)",
                         "window visible \(window.isVisible)",
                         "occluded \(hidden)",
                         "miniaturized \(window.isMiniaturized)",
                         "display " + (screen?.localizedName ?? "none") + (number.map { " (\($0))" } ?? ""),
                         "display asleep " + (sleeping.map { "\($0)" } ?? "not known")]
            parts.append("drawable \(Int(view.drawableSize.width)) x \(Int(view.drawableSize.height))")
            summary = parts.joined(separator: ", ")
            visible = window.isVisible && !hidden && !window.isMiniaturized && sleeping == false
        }
    }

    private var watchdog = DisplayWatchdog()
    private var history: [Stamped] = []
    private var track = PictureTrack()

    private static var waitSeconds: Int { Int(DisplayWatchdog.patience) }

    mutating func watch(renderer: MetalDisplay?, emulator: Emulator?, view: GuestView?, shownFrame: Int, running: Bool) {
        guard let renderer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let current = renderer.stages
        reportMetalTrouble(current)
        history.append((now, current))
        if history.count > Self.waitSeconds + 1 { history.removeFirst() }

        guard let emulator else { return }
        let latest = emulator.latest()
        track.note(frame: latest.frame, at: now)
        let pending = latest.frame != shownFrame || renderer.hasUnshownPicture
        let stalled = pending && current.committed == track.committed
        track.committed = current.committed
        let sighting = Sighting(view)

        guard let event = watchdog.check(behind: stalled, inSight: sighting.visible, now: now) else { return }
        if case .recovered(let after) = event {
            return DiagnosticLog.shared.write(String(format: "Display: pictures are shown again, %.0f s after the first one was not", after))
        }

        let state = latest.failure.map { "halted (\($0))" } ?? (running ? "running" : "paused")
        var report: [String] = [event == .frozen
            ? "Display: THE PICTURE STANDS STILL. The machine has a picture that no frame has shown for \(Self.waitSeconds) s, with the window in sight."
            : "Display: no frame shown for \(Self.waitSeconds) s while the window is out of sight or its display asleep; the machine has a picture waiting."]
        if let oldest = history.first {
            report.append(String(format: "  %.0f s before: %@", now - oldest.time, oldest.stages.description))
        }
        report += ["  now: \(current.description)",
                   "  view: \(sighting.summary)",
                   String(format: "  machine: %@, picture %d published %.0f s ago, picture %d handed to the display%@",
                          state, latest.frame, now - track.since, shownFrame,
                          renderer.hasUnshownPicture ? " and not shown" : "")]
        if event == .frozen { report.append("  sample: \(DiagnosticLog.shared.sample())") }
        DiagnosticLog.shared.write(report.joined(separator: "\n"))
    }

    private func reportMetalTrouble(_ current: DrawingStages) {
        guard let earlier = history.last?.stages else { return }
        if current.givenUp != earlier.givenUp {
            DiagnosticLog.shared.write("Display: \(current.givenUp) frame(s) not reported finished within a second; drawing goes on without them")
        }
        if current.errors != earlier.errors {
            DiagnosticLog.shared.write("Display: Metal reported \(current.errors) frame(s) finished with an error, the last: \(current.lastError ?? "none")")
        }
    }
}
