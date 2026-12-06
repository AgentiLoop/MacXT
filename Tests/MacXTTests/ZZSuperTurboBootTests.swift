// Opt-in exploration: boots a copy of a hard disk with Machine > Super Charger and says what
// the guest shows, how much the processor did and what its clock chip counted, every 20
// seconds of the devices' time, and at which of the seconds the processor was in the ROM:
// more than one run of them is a machine that started again. The disk is written: give
// it a copy. Requires File Viewer to appear before the time limit and the clock chip
// to count the same elapsed seconds as the devices.
//
// MACXT_ST_HD=/tmp/hd.img MACXT_ST_SPEED=2 swift test -c release --filter exploreSuperTurboBoot
// MACXT_ST_ROM (default ~/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN), MACXT_ST_COLOR,
// MACXT_ST_TURBO, MACXT_ST_SECONDS (default 240), MACXT_ST_OUT (folder for the pictures),
// MACXT_ST_MODEL (68030 with its ROM; default 68040), MACXT_ST_DIMENSION (the NeXTdimension
// board's EEPROM image: the text is then read from the board's screen).
// MACXT_ST_INSTALLER optionally keeps the read-only installation disk at SCSI ID 1
// while the newly installed hard disk boots at ID 0 to finish installation.
// MACXT_ST_FINISH_INSTALL accepts default packages, restarts after successful installation,
// and accepts the English/USA welcome defaults. Use a disposable disk and allow 900 seconds.
import Foundation
import Testing
@testable import MacXT

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ST_HD"] != nil))
func exploreSuperTurboBoot() throws {
    try checkSuperTurboBoot(ProcessInfo.processInfo.environment)
}

/// Opt-in standalone board/speed matrix. The supplied completed installation is only
/// copied, never booted directly. Each case deletes its disposable disk after checking.
/// MACXT_ST_MATRIX_HD, MACXT_ST_ROM and MACXT_ST_TURBO_ROM supply the disk and ROMs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ST_MATRIX_HD"] != nil),
      .serialized, arguments: MachineType.allCases, MachineSpeed.allCases)
func superTurboBoardBootMatrix(board: MachineType, speed: MachineSpeed) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_ST_MATRIX_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-st-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_ST_HD": disk.path, "MACXT_ST_MODEL": "68040",
               "MACXT_ST_SPEED": String(speed.rawValue),
               "MACXT_ST_SECONDS": input["MACXT_ST_SECONDS"] ?? "240",
               "MACXT_ST_ROM": try #require(input[board.isTurbo ? "MACXT_ST_TURBO_ROM" : "MACXT_ST_ROM"])]
    if board.isColor { env["MACXT_ST_COLOR"] = "1" }
    if board.isTurbo { env["MACXT_ST_TURBO"] = "1" }
    if let out = input["MACXT_ST_OUT"] {
        env["MACXT_ST_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("\(board.rawValue)-\(speed.rawValue)x").path
    }
    print("ST MATRIX \(board.rawValue) \(speed.rawValue)x")
    try checkSuperTurboBoot(env)
}

/// Opt-in NeXTdimension speed matrix. MACXT_ST_DIMENSION_HD is a completed installation;
/// MACXT_ST_DIMENSION supplies the EEPROM and MACXT_ST_ROM supplies the cube ROM.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ST_DIMENSION_HD"] != nil),
      .serialized, arguments: MachineSpeed.allCases)
func superTurboDimensionBootMatrix(speed: MachineSpeed) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_ST_DIMENSION_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-st-dimension-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_ST_HD": disk.path, "MACXT_ST_MODEL": "68040",
               "MACXT_ST_SPEED": String(speed.rawValue),
               "MACXT_ST_SECONDS": input["MACXT_ST_SECONDS"] ?? "240",
               "MACXT_ST_ROM": try #require(input["MACXT_ST_ROM"]),
               "MACXT_ST_DIMENSION": try #require(input["MACXT_ST_DIMENSION"])]
    if let out = input["MACXT_ST_OUT"] {
        env["MACXT_ST_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("NeXTdimension-\(speed.rawValue)x").path
    }
    print("ST MATRIX NeXTdimension \(speed.rawValue)x")
    try checkSuperTurboBoot(env)
}

private func checkSuperTurboBoot(_ env: [String: String]) throws {
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_ST_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    var targets = [0: hd]
    if let installer = env["MACXT_ST_INSTALLER"] {
        targets[1] = try SCSITarget(url: URL(fileURLWithPath: installer), medium: .disk)
    }
    let speed = try #require(MachineSpeed(rawValue: Int(env["MACXT_ST_SPEED"] ?? "2") ?? 0))
    let rom = env["MACXT_ST_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let model = try #require(CPUModel(rawValue: env["MACXT_ST_MODEL"] ?? "68040"))
    let board = try env["MACXT_ST_DIMENSION"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: model,
                                  machine: MachineType(color: env["MACXT_ST_COLOR"] != nil, turbo: env["MACXT_ST_TURBO"] != nil),
                                  scsiTargets: targets, dimensionROM: board, floppyDrive: model == .m68040, speed: speed)
    let out = env["MACXT_ST_OUT"]
    if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
    let seconds = Int(env["MACXT_ST_SECONDS"] ?? "240") ?? 240
    try #require(seconds > 0)
    let second = NeXTBus.instructions(forMicroseconds: 1_000_000, speed: speed)
    let started = ProcessInfo.processInfo.systemUptime, clock = machine.bus.clockSeconds
    var inROM: [Int] = []
    var firstFileViewer: Int?
    let finishInstall = env["MACXT_ST_FINISH_INSTALL"] != nil
    try #require(!finishInstall || env["MACXT_ST_INSTALLER"] != nil)
    var submittedInstall = false
    var submittedRestart = false
    var submittedWelcome = false
    var confirmedWelcome = false
    var releaseReturn = false
    for elapsed in 1...seconds {
        let before = machine.instructions
        do {
            if releaseReturn {
                let hold = NeXTBus.instructions(forMicroseconds: 80_000, speed: speed)
                try machine.run(instructions: hold, skippingIdle: true)
                try machine.bus.key(0x2A, down: false)
                releaseReturn = false
                try machine.run(instructions: second - hold, skippingIdle: true)
            } else {
                try machine.run(instructions: second, skippingIdle: true)
            }
        } catch {
            print("ST \(speed.rawValue)x FAILED at \(elapsed) s: \(error)")
            Issue.record("machine failed: \(error)")
            break
        }
        if machine.instructions == before {
            print("ST \(speed.rawValue)x CPU STOPPED at \(elapsed) s")
            Issue.record("CPU stopped")
            break
        }
        if (0x0100_0000..<0x0102_0000).contains(machine.cpu.programCounter) { inROM.append(elapsed) }
        guard elapsed % 20 == 0 else { continue }
        let picture = out.map { "\($0)/\(speed.rawValue)x-\(elapsed).png" }
        let text = try board == nil ? guestScreenText(machine, savingTo: picture) : boardScreenText(machine, savingTo: picture)
        if firstFileViewer == nil, text.contains(where: { $0.contains("File Viewer") }) {
            firstFileViewer = elapsed
            print("ST \(speed.rawValue)x first File Viewer at \(elapsed) device seconds")
        }
        if finishInstall, !submittedInstall, text.contains("Install NEXTSTEP"),
           text.contains("NEXTSTEP Software Packages"), text.contains("Install") {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedInstall = true
            print("ST \(speed.rawValue)x submitted graphical installation at \(elapsed) device seconds")
        }
        if finishInstall, submittedInstall, !submittedRestart,
           text.contains(where: { $0.contains("NEXTSTEP has been installed successfully") }),
           text.contains(where: { $0.hasPrefix("Restart") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedRestart = true
            print("ST \(speed.rawValue)x submitted installer restart at \(elapsed) device seconds")
        }
        if finishInstall, !submittedWelcome, text.contains("Select your language"),
           text.contains("Select your keyboard"), text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedWelcome = true
            print("ST \(speed.rawValue)x accepted welcome defaults at \(elapsed) device seconds")
        }
        if finishInstall, submittedWelcome, !confirmedWelcome,
           text.contains(where: { $0.contains("selected the English language and the USA") }),
           text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            confirmedWelcome = true
            print("ST \(speed.rawValue)x confirmed English/USA at \(elapsed) device seconds")
        }
        #expect(machine.bus.clockSeconds - clock == elapsed)
        print(String(format: "ST %dx devices %d s, clock chip +%d s, host %.0f s, executed %dM of %dM, PC $%08X",
                     speed.rawValue, elapsed, machine.bus.clockSeconds - clock, ProcessInfo.processInfo.systemUptime - started,
                     (machine.instructions - machine.idleInstructions) / 1_000_000, machine.instructions / 1_000_000,
                     machine.cpu.programCounter))
        print("ST \(speed.rawValue)x in the ROM at \(inROM) s")
        print("ST \(speed.rawValue)x TEXT " + text.joined(separator: " | "))
    }
    #expect(firstFileViewer != nil, "File Viewer did not appear within \(seconds) device seconds")
    let ram = machine.bus.ram
    for base in [0x1FF_E100, 0x3FF_E100, 0x7FF_E100] where base + 0x100C < ram.count
        && ram[base..<base + 4].elementsEqual([0x00, 0x06, 0x30, 0x61]) {
        print("ST \(speed.rawValue)x KLOG " + String(decoding: ram[base + 12..<base + 0x100C].filter { $0 != 0 }, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ¶ "))
    }
}
