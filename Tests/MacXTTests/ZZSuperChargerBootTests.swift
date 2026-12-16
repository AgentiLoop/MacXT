import EmulatorMedia // TEMP
import NeXTdimension
import SCSITargetKit
import UserModeNetwork
// Opt-in exploration: boots a copy of a hard disk with Machine > Super Charger and says what
// the guest shows, how much the processor did and what its clock chip counted, every 20
// seconds of the devices' time, and at which of the seconds the processor was in the ROM:
// more than one run of them is a machine that started again. The disk is written: give
// it a copy. Requires File Viewer to appear before the time limit and the clock chip
// to count the same elapsed seconds as the devices.
//
// MACXT_SC_HD=/tmp/hd.img MACXT_SC_SPEED=2 swift test -c release --filter exploreSuperChargerBoot
// MACXT_SC_ROM (default ~/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN), MACXT_SC_COLOR,
// MACXT_SC_TURBO, MACXT_SC_SECONDS (default 240), MACXT_SC_OUT (folder for the pictures),
// MACXT_SC_MODEL (default 68040), MACXT_SC_DIMENSION (the NeXTdimension
// board's EEPROM image: the text is then read from the board's screen).
// MACXT_SC_INSTALLER optionally keeps the read-only installation disk at SCSI ID 1
// while the newly installed hard disk boots at ID 0 to finish installation.
// MACXT_SC_FINISH_INSTALL accepts default packages, restarts after successful installation,
// and accepts the English/USA welcome defaults. Use a disposable disk and allow 900 seconds.
import Foundation
import Testing
@testable import MacXTCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SC_HD"] != nil))
func exploreSuperChargerBoot() throws {
    try checkSuperChargerBoot(ProcessInfo.processInfo.environment)
}

/// Opt-in standalone board/speed matrix. The supplied completed installation is only
/// copied, never booted directly. Each case deletes its disposable disk after checking.
/// MACXT_SC_MATRIX_HD, MACXT_SC_ROM and MACXT_SC_TURBO_ROM supply the disk and ROMs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SC_MATRIX_HD"] != nil),
      .serialized, arguments: MachineType.allCases, MachineSpeed.allCases)
func superChargerBoardBootMatrix(board: MachineType, speed: MachineSpeed) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_SC_MATRIX_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-sc-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_SC_HD": disk.path, "MACXT_SC_MODEL": "68040",
               "MACXT_SC_SPEED": String(speed.rawValue),
               "MACXT_SC_SECONDS": input["MACXT_SC_SECONDS"] ?? "240",
               "MACXT_SC_ROM": try #require(input[board.isTurbo ? "MACXT_SC_TURBO_ROM" : "MACXT_SC_ROM"])]
    if board.isColor { env["MACXT_SC_COLOR"] = "1" }
    if board.isTurbo { env["MACXT_SC_TURBO"] = "1" }
    if let out = input["MACXT_SC_OUT"] {
        env["MACXT_SC_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("\(board.rawValue)-\(speed.rawValue)x").path
    }
    print("SC MATRIX \(board.rawValue) \(speed.rawValue)x")
    try checkSuperChargerBoot(env)
}

/// Opt-in NeXTdimension speed matrix. MACXT_SC_DIMENSION_HD is a completed installation;
/// MACXT_SC_DIMENSION supplies the EEPROM and MACXT_SC_ROM supplies the cube ROM.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SC_DIMENSION_HD"] != nil),
      .serialized, arguments: MachineSpeed.allCases)
func superChargerDimensionBootMatrix(speed: MachineSpeed) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_SC_DIMENSION_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-sc-dimension-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_SC_HD": disk.path, "MACXT_SC_MODEL": "68040",
               "MACXT_SC_SPEED": String(speed.rawValue),
               "MACXT_SC_SECONDS": input["MACXT_SC_SECONDS"] ?? "240",
               "MACXT_SC_ROM": try #require(input["MACXT_SC_ROM"]),
               "MACXT_SC_DIMENSION": try #require(input["MACXT_SC_DIMENSION"])]
    if let out = input["MACXT_SC_OUT"] {
        env["MACXT_SC_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("NeXTdimension-\(speed.rawValue)x").path
    }
    print("SC MATRIX NeXTdimension \(speed.rawValue)x")
    try checkSuperChargerBoot(env)
}

func checkSuperChargerBoot(_ env: [String: String]) throws {
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_SC_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    var targets = [0: hd]
    if let installer = env["MACXT_SC_INSTALLER"] {
        targets[1] = try SCSITarget(url: URL(fileURLWithPath: installer), medium: .disk)
    }
    let speed = try #require(MachineSpeed(rawValue: Int(env["MACXT_SC_SPEED"] ?? "2") ?? 0))
    let rom = env["MACXT_SC_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let model = try #require(CPUModel(rawValue: env["MACXT_SC_MODEL"] ?? "68040"))
    let board = try env["MACXT_SC_DIMENSION"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: model,
                                  machine: MachineType(color: env["MACXT_SC_COLOR"] != nil, turbo: env["MACXT_SC_TURBO"] != nil),
                                  scsiTargets: targets, dimensionROM: board,
                                  dimensionScreen: ScreenSize.all.first { $0.option == env["MACXT_SC_DIMENSION_SCREEN"] } ?? .standard,
                                  floppyDrive: model == .m68040, speed: speed)
    machine.bootROMAtNormalSpeed = true
    if env["MACXT_SC_GRAPHICAL"] != nil { machine.bus.verboseBoot = false }
    if env["MACXT_SC_I860XP"] != nil { machine.bus.dimension?.cpu.reset(model: .xp) }
    if let floppy = env["MACXT_SC_FLOPPY"] { // TEMP
        try machine.insert(Media(url: URL(fileURLWithPath: floppy), writable: ProcessInfo.processInfo.environment["MACXT_SC_FLOPPY_RW"] != nil), in: .floppy)
    }
    // Opt-in network smoke test; use only a disposable disk, as for other boot checks.
    let network = env["MACXT_SC_NETWORK"] == "1" ? UserNetwork() : nil
    machine.bus.network = network
    defer { network?.stop() }
    let out = env["MACXT_SC_OUT"]
    if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
    let seconds = Int(env["MACXT_SC_SECONDS"] ?? "240") ?? 240
    try #require(seconds > 0)
    let second = machine.bus.instructions(forMicroseconds: 1_000_000)
    machine.bus.clockSeconds = Int(Date().timeIntervalSince1970)
    let started = ProcessInfo.processInfo.systemUptime, clock = machine.bus.clockSeconds
    var inROM: [Int] = []
    var firstFileViewer: Int?
    let finishInstall = env["MACXT_SC_FINISH_INSTALL"] != nil
    try #require(!finishInstall || env["MACXT_SC_INSTALLER"] != nil)
    var submittedInstall = false
    var submittedRestart = false
    var submittedWelcome = false
    var confirmedWelcome = false
    var releaseReturn = false
    for elapsed in 1...seconds {
        let before = machine.instructions
        do {
            if releaseReturn {
                let hold = machine.bus.instructions(forMicroseconds: 80_000)
                try machine.run(instructions: hold, skippingIdle: true)
                try machine.bus.key(0x2A, down: false)
                releaseReturn = false
                try machine.run(instructions: second - hold, skippingIdle: true)
            } else {
                try machine.run(instructions: second, skippingIdle: true)
            }
        } catch {
            print("SC \(speed.rawValue)x FAILED at \(elapsed) s: \(error)")
            Issue.record("machine failed: \(error)")
            break
        }
        if machine.instructions == before {
            print("SC \(speed.rawValue)x CPU STOPPED at \(elapsed) s")
            Issue.record("CPU stopped")
            break
        }
        if (0x0100_0000..<0x0102_0000).contains(machine.cpu.programCounter) { inROM.append(elapsed) }
        if let every = env["MACXT_SC_EVERY"].flatMap(Int.init), board != nil, elapsed % every == 0 {
            let main = try guestScreenText(machine, savingTo: nil).joined(separator: " | ")
            let slot = try boardScreenText(machine, savingTo: nil).joined(separator: " | ")
            print("SC EVERY \(elapsed) s host \(Int(ProcessInfo.processInfo.systemUptime - started)) executed \((machine.instructions - machine.idleInstructions) / 1_000_000)M board writes \(machine.bus.dimension?.board.vramWrites ?? 0) MAIN \(main.prefix(80)) BOARD \(slot.prefix(60))")
        }
        guard elapsed % 20 == 0 else { continue }
        let picture = out.map { "\($0)/\(speed.rawValue)x-\(elapsed).png" }
        let text = try board == nil ? guestScreenText(machine, savingTo: picture) : boardScreenText(machine, savingTo: picture)
        if firstFileViewer == nil, text.contains(where: { $0.contains("File Viewer") }) {
            firstFileViewer = elapsed
            print("SC \(speed.rawValue)x first File Viewer at \(elapsed) device seconds")
        }
        if finishInstall, !submittedInstall, text.contains("Install NEXTSTEP"),
           text.contains("NEXTSTEP Software Packages"), text.contains("Install") {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedInstall = true
            print("SC \(speed.rawValue)x submitted graphical installation at \(elapsed) device seconds")
        }
        if finishInstall, submittedInstall, !submittedRestart,
           text.contains(where: { $0.contains("NEXTSTEP has been installed successfully") }),
           text.contains(where: { $0.hasPrefix("Restart") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedRestart = true
            print("SC \(speed.rawValue)x submitted installer restart at \(elapsed) device seconds")
        }
        if finishInstall, !submittedWelcome, text.contains("Select your language"),
           text.contains("Select your keyboard"), text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedWelcome = true
            print("SC \(speed.rawValue)x accepted welcome defaults at \(elapsed) device seconds")
        }
        if finishInstall, submittedWelcome, !confirmedWelcome,
           text.contains(where: { $0.contains("selected the English language and the USA") }),
           text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            confirmedWelcome = true
            print("SC \(speed.rawValue)x confirmed English/USA at \(elapsed) device seconds")
        }
        #expect(machine.bus.clockSeconds - clock == elapsed)
        print(String(format: "SC %dx devices %d s, clock chip +%d s, host %.0f s, executed %dM of %dM, PC $%08X",
                     speed.rawValue, elapsed, machine.bus.clockSeconds - clock, ProcessInfo.processInfo.systemUptime - started,
                     (machine.instructions - machine.idleInstructions) / 1_000_000, machine.instructions / 1_000_000,
                     machine.cpu.programCounter))
        print("SC \(speed.rawValue)x in the ROM at \(inROM) s")
        print("SC \(speed.rawValue)x TEXT " + text.joined(separator: " | "))
    }
    #expect(firstFileViewer != nil, "File Viewer did not appear within \(seconds) device seconds")
    let ram = machine.bus.ram
    for base in [0x1FF_E100, 0x3FF_E100, 0x7FF_E100] where base + 0x100C < ram.count
        && ram[base..<base + 4].elementsEqual([0x00, 0x06, 0x30, 0x61]) {
        print("SC \(speed.rawValue)x KLOG " + String(decoding: ram[base + 12..<base + 0x100C].filter { $0 != 0 }, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ¶ "))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_STEPSTAT"] != nil))
func instructionThroughput() throws {
    let env = ProcessInfo.processInfo.environment
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_STEPSTAT_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    let board = try env["MACXT_STEPSTAT_ND"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_STEPSTAT_ROM"]))),
                                  model: .m68040, machine: env["MACXT_STEPSTAT_TURBO"] != nil ? .cubeTurbo : .cube,
                                  scsiTargets: [0: hd], dimensionROM: board, floppyDrive: true,
                                  speed: try #require(Int(env["MACXT_STEPSTAT_X"] ?? "1").flatMap { MachineSpeed(rawValue: $0) }))
    let second = machine.bus.instructions(forMicroseconds: 1_000_000)
    let start = ProcessInfo.processInfo.systemUptime
    let seconds = try #require(Int(env["MACXT_STEPSTAT_SECONDS"] ?? "40"))
    try #require(seconds > 0)
    for _ in 1...seconds { try machine.run(instructions: second, skippingIdle: true) }
    let host = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "THROUGHPUT %@ %@x%@  %llu instructions in %.1f host s = %.1f M/s",
                 env["MACXT_STEPSTAT_TURBO"] != nil ? "turbo" : "std  ", env["MACXT_STEPSTAT_X"] ?? "1",
                 board == nil ? "    " : " +ND", UInt64(machine.instructions), host,
                 Double(machine.instructions) / host / 1e6))
}
