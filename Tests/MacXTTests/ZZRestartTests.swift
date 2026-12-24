import Foundation
import M68K
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore
@testable import MacXTMachine

/// NeXTSTEP started, reset while it runs and started again, on the app's emulation thread. Opt-in: MACXT_RESTART_HD (cloned),
/// MACXT_RESTART_ROM, MACXT_RESTART_TURBO, MACXT_RESTART_TIMES.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RESTART_HD"] != nil))
func aRunningGuestCanBeReset() async throws {
    let environment = ProcessInfo.processInfo.environment
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: environment["MACXT_RESTART_HD"]!), to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let session = EmulatorSession(arguments: ["MacXT"])
    if environment["MACXT_RESTART_TURBO"] != nil { session.machine = .cubeTurbo }
    (session.cdDrive, session.compiledCode, session.romURL, session.hardDiskURL) = (false, true, URL(fileURLWithPath: environment["MACXT_RESTART_ROM"]!), disk)
    let unseen = try #require(UnseenSession(session))
    defer { unseen.end() }
    session.start()
    for turn in 0..<(Int(environment["MACXT_RESTART_TIMES"] ?? "3") ?? 3) {
        if turn > 0 { session.reset() }
        try await Task.sleep(for: .seconds(turn == 0 ? 50 : 65))
        // The desktop is mostly dark gray; a panic or the console is a white window on it.
        let video = try #require(session.emulator?.latest().video), white = video.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        print("RESTART turn \(turn): white \(white * 100 / video.count) %, \(session.emulator?.latest().instructions ?? 0) instructions, \(session.notice ?? "-")")
    }
}

/// The same without the app: eight machines side by side, each reset at another moment of its running system, again and
/// again. Counts the starts that end with the kernel's console in place of the desktop. Opt-in: MACXT_RESETS is the seconds
/// to go on for; MACXT_RESTART_HD, MACXT_RESTART_ROM and MACXT_RESTART_TURBO as above; -c release.
/// MACXT_RESETS_WITH names what the app adds: net, floppy, now (today's date), slices.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RESETS"] != nil))
func manyResetsOfARunningGuest() async throws {
    let environment = ProcessInfo.processInfo.environment, rom = try Data(contentsOf: URL(fileURLWithPath: environment["MACXT_RESTART_ROM"]!))
    let source = URL(fileURLWithPath: environment["MACXT_RESTART_HD"]!), turbo = environment["MACXT_RESTART_TURBO"] != nil
    let end = Date().addingTimeInterval(Double(environment["MACXT_RESETS"]!) ?? 150), with = environment["MACXT_RESETS_WITH"] ?? ""
    let results = try await withThrowingTaskGroup(of: (starts: Int, bad: [String]).self) { group in
        for lane in 0..<8 {
            group.addTask {
                let disk = FileManager.default.temporaryDirectory.appendingPathComponent("resets-\(UUID().uuidString).img")
                try FileManager.default.copyItem(at: source, to: disk)
                defer { try? FileManager.default.removeItem(at: disk) }
                var hd = try SCSITarget(writableDisk: disk)
                hd.clockTime = with.contains("now") ? Int(Date().timeIntervalSince1970) : 1_798_000_000
                let machine = try NeXTMachine(rom: rom, model: .m68040, turbo: turbo, scsiTargets: [0: hd], floppyDrive: with.contains("floppy"))
                machine.blocks = MC68040BlockCache()
                if with.contains("net") { machine.network = UserNetwork() }
                // "slices": a guest millisecond at a time, as the app runs it.
                func run(_ seconds: Double) throws {
                    let end = machine.instructions + Int(seconds * Double(machine.instructionsPerSecond)), slice = with.contains("slices") ? machine.instructionsPerSecond / 1000 : Int.max
                    while machine.instructions < end { try machine.run(instructions: min(slice, end - machine.instructions), skippingIdle: true) }
                }
                var starts = 0, bad: [String] = []
                while Date() < end {
                    try run(45)
                    starts += 1
                    // The desktop is mostly dark gray; the console of a kernel that gave up is a white window. So is that of one
                    // that still checks its disk, which was not shut down, or waits for the network, whose answers take the
                    // Mac's time and not the guest's: that one gets up to five minutes more.
                    func white() -> Int { let picture = machine.video.prefix(machine.pictureBytes); return picture.reduce(0) { $0 + ($1 == 0 ? 1 : 0) } * 100 / picture.count }
                    if white() > 30 {
                        for _ in 0..<5 where white() > 30 { try run(60) }
                        if white() > 30 {
                            bad.append("lane \(lane) start \(starts): \(white()) % white, PC $\(String(machine.programCounter, radix: 16))")
                            if let folder = environment["MACXT_RESTART_PICTURES"], bad.count <= 3 {
                                let size = (machine.screen.width, machine.screen.height)
                                try (Data("P6 \(size.0) \(size.1) 255\n".utf8) + Data(machine.rgbaFrame().enumerated().filter { $0.offset % 4 != 3 }.map(\.element)))
                                    .write(to: URL(fileURLWithPath: "\(folder)/lane\(lane)-start\(starts).ppm"))
                            }
                        }
                    }
                    try run(Double((starts * 37 + lane * 13) % 50) / 10 + 0.0137 * Double(lane))
                    try machine.reset()
                }
                return (starts, bad)
            }
        }
        return try await group.reduce(into: (starts: 0, bad: [String]())) { $0.starts += $1.starts; $0.bad += $1.bad }
    }
    print("RESETS \(turbo ? "Turbo" : "cube"): \(results.bad.count) of \(results.starts) starts did not reach the desktop", results.bad)
    #expect(results.bad.isEmpty)
}
