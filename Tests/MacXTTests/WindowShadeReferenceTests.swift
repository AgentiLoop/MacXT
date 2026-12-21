import EmulatorAudio
import Foundation
import SCSITargetKit
import Testing
@testable import MacXTMachine

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SHADE_HD"] != nil))
func windowShadeReferenceCapture() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_SHADE_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("shade-run-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var target = try SCSITarget(writableDisk: disk)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let rom = URL(fileURLWithPath: try #require(env["MACXT_SOUND_TURBO_ROM"]))
    let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: .m68040,
                                  machine: MachineType(color: true, turbo: true), scsiTargets: [0: target])
    let sink = SoundBuffer()
    machine.soundSink = sink
    var samples = 0, nonzero = 0
    for tick in 0..<30_000 {
        try machine.run(instructions: machine.instructions(forMicroseconds: 10_000), skippingIdle: true)
        try #require(!machine.isStopped)
        let output = sink.take(frames: SoundBuffer.rate)
        samples += output.count
        nonzero += output.filter { $0 != 0 }.count
        if tick % 3_000 == 0 { print("SHADE t=\(tick / 100) samples=\(samples) nonzero=\(nonzero)") }
    }
    print("SHADE screen=\(try guestScreenText(machine).joined(separator: " | "))")
    print("SHADE total samples=\(samples) nonzero=\(nonzero) disk=\(disk.path)")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["boot/harness/ufs2.py", disk.path, "cat", "/ws.log"]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(nonzero > 0)
}
