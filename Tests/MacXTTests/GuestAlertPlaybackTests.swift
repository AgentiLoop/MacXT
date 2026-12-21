import EmulatorAudio
import Foundation
import SCSITargetKit
import Testing
@testable import MacXTMachine

// F1: KMS/CLEANROOM_SPEC.md Part 4 records guest Command-key alerts.
// This checks guest-driven playback, not a waveform or hardware timing oracle.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PLAYBACK_HD"] != nil),
      .serialized, arguments: MachineType.allCases)
func guestAlertPlayback(board: MachineType) throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_PLAYBACK_HD"]))
    let disk = FileManager.default.temporaryDirectory
        .appendingPathComponent("macxt-playback-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var target = try SCSITarget(writableDisk: disk)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let rom = try #require(env[board.isTurbo ? "MACXT_SOUND_TURBO_ROM" : "MACXT_SOUND_ROM"])
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)),
                                  model: .m68040, machine: board, scsiTargets: [0: target])
    let sink = SoundBuffer()
    machine.soundSink = sink

    // Drain at 10 ms intervals, including boot, so old audio cannot satisfy a probe.
    func capture(_ milliseconds: Int) throws -> (samples: Int, nonzero: Int) {
        var samples = 0, nonzero = 0
        for _ in 0..<(milliseconds / 10) {
            try machine.run(instructions: machine.instructions(forMicroseconds: 10_000), skippingIdle: true)
            try #require(!machine.isStopped)
            let output = sink.take(frames: SoundBuffer.rate)
            samples += output.count
            nonzero += output.filter { $0 != 0 }.count
        }
        return (samples, nonzero)
    }

    _ = try capture(240_000)
    let screen = try guestScreenText(machine).joined(separator: " | ")
    print("PLAYBACK \(source.lastPathComponent) \(board.rawValue) SCREEN \(screen)")
    try #require(screen.contains("File Viewer"))
    let control = try capture(2_000)
    print("PLAYBACK control samples=\(control.samples) nonzero=\(control.nonzero)")
    try #require(control.samples == 0, "Idle control must not supply the alert's audio")

    for attempt in 1...2 {
        try machine.bus.key(0x2D, modifiers: 0x08, down: true)
        let held = try capture(80)
        try machine.bus.key(0x2D, modifiers: 0x08, down: false)
        let released = try capture(2_000)
        let nonzero = held.nonzero + released.nonzero
        print("PLAYBACK alert=\(attempt) samples=\(held.samples + released.samples) nonzero=\(nonzero)")
        #expect(nonzero > 0, "Each guest-triggered alert must deliver nonzero samples")
        let quiet = try capture(2_000)
        print("PLAYBACK quiet=\(attempt) samples=\(quiet.samples) nonzero=\(quiet.nonzero)")
        #expect(quiet.samples == 0, "Playback must finish before the next alert")
    }
}
