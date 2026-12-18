// Does showing a picture only once the guest has finished drawing it help? (BeigeBox's
// FrameHold idea; MacXT's Emulator already does this with its Drawing rule: a picture is
// published after 10,000 instructions without a video-memory write, or after 1 guest second
// of continuous drawing and then every 0.1 s.)
//
// One headless boot is watched under two rules at once:
//   before: a picture every 1/60 guest second, whatever state video memory is in;
//   after:  MacXT's Drawing rule.
// A picture is "half drawn" when it was taken during a drawing and differs from the picture
// that drawing ends with. The disk is a copy, deleted afterwards.
//
//   MACXT_DRAW_HD=boot/nextstep33-hd.img MACXT_DRAW_ROM=roms/68040/Rev_2.5_v66.BIN \
//   swift test -c release --filter drawingRuleAgainstFixedRate
import Foundation
import SCSITargetKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DRAW_HD"] != nil))
func drawingRuleAgainstFixedRate() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_DRAW_HD"]))
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-rule-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    var hd = try SCSITarget(writableDisk: copy)
    hd.clockTime = Int(Date().timeIntervalSince1970)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_DRAW_ROM"]))),
                                  model: .m68040, machine: MachineType(color: env["MACXT_DRAW_COLOR"] != nil, turbo: false),
                                  scsiTargets: [0: hd], floppyDrive: true)
    let ips = machine.bus.instructionsPerSecond
    let total = Int(Double(env["MACXT_DRAW_SECONDS"] ?? "100")! * Double(ips))
    let frameEvery = ips / 60, lookEvery = 1_000, quietAfter = 10_000
    let count = machine.bus.pictureBytes
    func picture() -> [UInt8] { Array(machine.bus.video.prefix(count)) }

    var seenWrites = machine.bus.videoWrites
    var active = false, startedAt = 0, lastWrite = 0
    var limit = 1.0
    var nextFrame = frameEvery
    var lastFixed = picture()
    var fixed = (shown: 0, duringDrawing: 0, halfDrawn: 0)
    var rule = (shown: 0, duringDrawing: 0, halfDrawn: 0)
    var pendingFixed: [[UInt8]] = [], pendingRule: [[UInt8]] = []
    var drawings = 0
    let started = Date()

    while machine.instructions < total {
        let before = machine.instructions
        try machine.run(instructions: lookEvery, skippingIdle: true)
        let now = machine.instructions
        let writes = machine.bus.videoWrites
        if writes != seenWrites {
            seenWrites = writes
            lastWrite = now
            if !active { active = true; startedAt = before }
        }
        // Before: a picture at every 1/60 s.
        while now >= nextFrame {
            nextFrame += frameEvery
            let shot = picture()
            if shot != lastFixed {
                lastFixed = shot
                fixed.shown += 1
                if active { fixed.duringDrawing += 1; pendingFixed.append(shot) }
            }
        }
        // After: MacXT's Drawing rule.
        if active, Double(now - startedAt) / Double(ips) >= limit {
            rule.shown += 1
            rule.duringDrawing += 1
            pendingRule.append(picture())
            startedAt = now
            limit = 0.1
        } else if active, now - lastWrite >= quietAfter {
            let finished = picture()
            rule.shown += 1
            drawings += 1
            fixed.halfDrawn += pendingFixed.filter { $0 != finished }.count
            rule.halfDrawn += pendingRule.filter { $0 != finished }.count
            pendingFixed = []; pendingRule = []
            active = false
            limit = 1.0
        }
    }
    print(String(format: "DRAWING %d drawings in %.0f guest s (%.1f host s)", drawings,
                 Double(machine.instructions) / Double(ips), Date().timeIntervalSince(started)))
    print("DRAWING before (60 Hz): \(fixed.shown) pictures shown, \(fixed.duringDrawing) taken during a drawing, \(fixed.halfDrawn) half drawn")
    print("DRAWING after (rule):   \(rule.shown) pictures shown, \(rule.duringDrawing) taken during a drawing, \(rule.halfDrawn) half drawn")
    #expect(rule.halfDrawn <= fixed.halfDrawn)
}
