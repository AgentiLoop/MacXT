import M68K
import EmulatorMedia // TEMP
import N10Clock
import GuestScreen
import SCSITargetKit
import UserModeNetwork
// Opt-in exploration: boots a copy of a hard disk and says what
// the guest shows, how much the processor did and what its clock chip counted, every 20
// seconds of the devices' time, and at which of the seconds the processor was in the ROM:
// more than one run of them is a machine that started again. The disk is written: give
// it a copy. Requires File Viewer to appear before the time limit and the clock chip
// to count the same elapsed seconds as the devices.
//
// MACXT_BOOT_HD=/tmp/hd.img swift test -c release --filter exploreDiskBoot
// MACXT_BOOT_ROM (default ~/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN), MACXT_BOOT_COLOR,
// MACXT_BOOT_TURBO, MACXT_BOOT_SECONDS (default 240), MACXT_BOOT_OUT (folder for the pictures),
// MACXT_BOOT_MODEL (default 68040), MACXT_BOOT_DIMENSION (the NeXTdimension
// board's EEPROM image: the text is then read from the board's screen).
// MACXT_BOOT_INSTALLER optionally keeps the read-only installation disk at SCSI ID 1
// while the newly installed hard disk boots at ID 0 to finish installation.
// MACXT_BOOT_FINISH_INSTALL accepts default packages, restarts after successful installation,
// and accepts the English/USA welcome defaults. Use a disposable disk and allow 900 seconds.
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_HD"] != nil))
func exploreDiskBoot() throws {
    try checkDiskBoot(ProcessInfo.processInfo.environment)
}

/// Opt-in standalone board matrix. The supplied completed installation is only
/// copied, never booted directly. Each case deletes its disposable disk after checking.
/// MACXT_BOOT_MATRIX_HD, MACXT_BOOT_ROM and MACXT_BOOT_TURBO_ROM supply the disk and ROMs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_MATRIX_HD"] != nil),
      .serialized, arguments: MachineType.allCases)
func boardBootMatrix(board: MachineType) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_BOOT_MATRIX_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_BOOT_HD": disk.path, "MACXT_BOOT_MODEL": "68040",
               "MACXT_BOOT_SECONDS": input["MACXT_BOOT_SECONDS"] ?? "240",
               "MACXT_BOOT_ROM": try #require(input[board.isTurbo ? "MACXT_BOOT_TURBO_ROM" : "MACXT_BOOT_ROM"])]
    if board.isColor { env["MACXT_BOOT_COLOR"] = "1" }
    if board.isTurbo { env["MACXT_BOOT_TURBO"] = "1" }
    if let out = input["MACXT_BOOT_OUT"] {
        env["MACXT_BOOT_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent(board.rawValue).path
    }
    print("BOOT MATRIX \(board.rawValue)")
    try checkDiskBoot(env)
}

/// Opt-in NeXTdimension boot. MACXT_BOOT_DIMENSION_HD is a completed installation;
/// MACXT_BOOT_DIMENSION supplies the EEPROM and MACXT_BOOT_ROM supplies the cube ROM.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_DIMENSION_HD"] != nil))
func dimensionBoot() throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_BOOT_DIMENSION_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-dimension-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var env = ["MACXT_BOOT_HD": disk.path, "MACXT_BOOT_MODEL": "68040",
               "MACXT_BOOT_SECONDS": input["MACXT_BOOT_SECONDS"] ?? "240",
               "MACXT_BOOT_ROM": try #require(input["MACXT_BOOT_ROM"]),
               "MACXT_BOOT_DIMENSION": try #require(input["MACXT_BOOT_DIMENSION"])]
    if let out = input["MACXT_BOOT_OUT"] {
        env["MACXT_BOOT_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("NeXTdimension").path
    }
    print("BOOT NeXTdimension")
    try checkDiskBoot(env)
}

enum GuestRAMLayout: CaseIterable {
    case mixed, singleBank, smallBanks, full

    func banks(for board: MachineType) -> [Int] {
        switch self {
        case .mixed: return board.isTurbo ? [8, 0, 2, 32] : board.isColor ? [2, 0, 8, 2] : [4, 0, 1, 16]
        case .singleBank: return board.isTurbo ? [32, 0, 0, 0] : board.isColor ? [8, 0, 0, 0] : [16, 0, 0, 0]
        case .smallBanks: return Array(repeating: board.isTurbo ? 8 : board.isColor ? 2 : 4, count: 4)
        case .full: return Array(repeating: board.facts.mainMemoryBytes / (4 << 20), count: 4)
        }
    }
}

/// Each layout boots a disposable copy of MACXT_BANKED_BOOT_HD in both execution
/// modes. The source installation is never opened writable.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BANKED_BOOT_HD"] != nil),
      .serialized, arguments: MachineType.allCases, GuestRAMLayout.allCases)
func bankedGuestBoot(board: MachineType, layout: GuestRAMLayout) throws {
    let input = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(input["MACXT_BANKED_BOOT_HD"]))
    for jit in [false, true] {
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-banked-boot-\(UUID().uuidString).img")
        try FileManager.default.copyItem(at: source, to: disk)
        defer { try? FileManager.default.removeItem(at: disk) }
        var env = ["MACXT_BOOT_HD": disk.path, "MACXT_BOOT_MODEL": "68040",
                   "MACXT_BOOT_SECONDS": input["MACXT_BOOT_SECONDS"] ?? "240",
                   "MACXT_BOOT_ROM": try #require(input[board.isTurbo ? "MACXT_BOOT_TURBO_ROM" : "MACXT_BOOT_ROM"])]
        if board.isColor { env["MACXT_BOOT_COLOR"] = "1" }
        if board.isTurbo { env["MACXT_BOOT_TURBO"] = "1" }
        if let out = input["MACXT_BOOT_OUT"] {
            env["MACXT_BOOT_OUT"] = URL(fileURLWithPath: out)
                .appendingPathComponent("\(board.rawValue)-\(layout)-jit-\(jit)").path
        }
        let banks = layout.banks(for: board)
        print("BANKED BOOT \(board.rawValue) layout=\(layout) jit=\(jit) banks=\(banks)")
        try checkDiskBoot(env, ramBankMegabytes: banks, jit: jit)
    }
}

func checkDiskBoot(_ env: [String: String], ramBankMegabytes: [Int]? = nil, jit: Bool = false) throws {
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_BOOT_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    var targets = [0: hd]
    if let installer = env["MACXT_BOOT_INSTALLER"] {
        targets[1] = try SCSITarget(url: URL(fileURLWithPath: installer), medium: .disk)
    }
    let rom = env["MACXT_BOOT_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let model = try #require(CPUModel(rawValue: env["MACXT_BOOT_MODEL"] ?? "68040"))
    let board = try env["MACXT_BOOT_DIMENSION"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: model,
                                  machine: MachineType(color: env["MACXT_BOOT_COLOR"] != nil, turbo: env["MACXT_BOOT_TURBO"] != nil),
                                  scsiTargets: targets, dimensionROM: board,
                                  dimensionScreen: ScreenSize.all.first { $0.option == env["MACXT_BOOT_DIMENSION_SCREEN"] } ?? .standard,
                                  floppyDrive: model == .m68040, ramBankMegabytes: ramBankMegabytes)
    if jit {
        machine.blocks = MC68040BlockCache()
        _ = try #require(machine.blocks)
    }
    defer {
        if let ramBankMegabytes {
            #expect(machine.ramBankMegabytes == ramBankMegabytes)
            #expect(machine.mainMemoryBytes == ramBankMegabytes.reduce(0, +) << 20)
            let translation = machine.cpu.m68040.translationControlRegister
            print("BANKED BOOT final TC=$\(String(translation, radix: 16))")
            #expect(translation & 0x8000 != 0)
            let full = machine.bus.ramBanks.isFull
            #expect((machine.bus.directMemory() != nil) == full)
            if let blocks = machine.blocks {
                #expect(blocks.instructions > blocks.interpreted)
                #expect(blocks.directMemoryAccess == full)
                if !full { #expect(blocks.directStores == 0) }
            }
        }
    }
    if env["MACXT_BOOT_GRAPHICAL"] != nil { machine.bus.verboseBoot = false }
    if let board = machine.bus.dimension {
        N10Clock.fit(board, model: env["MACXT_BOOT_I860XP"] != nil ? .n11 : .n10)
    }
    if let floppy = env["MACXT_BOOT_FLOPPY"] { // TEMP
        try machine.insert(Media(url: URL(fileURLWithPath: floppy), writable: ProcessInfo.processInfo.environment["MACXT_BOOT_FLOPPY_RW"] != nil), in: .floppy)
    }
    // Opt-in network smoke test; use only a disposable disk, as for other boot checks.
    let network = env["MACXT_BOOT_NETWORK"] == "1" ? UserNetwork() : nil
    machine.bus.network = network
    defer { network?.stop() }
    let out = env["MACXT_BOOT_OUT"]
    if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
    let seconds = Int(env["MACXT_BOOT_SECONDS"] ?? "240") ?? 240
    try #require(seconds > 0)
    let second = machine.bus.instructions(forMicroseconds: 1_000_000)
    machine.bus.clockSeconds = Int(Date().timeIntervalSince1970)
    let started = ProcessInfo.processInfo.systemUptime, clock = machine.bus.clockSeconds
    var inROM: [Int] = []
    var firstFileViewer: Int?
    let finishInstall = env["MACXT_BOOT_FINISH_INSTALL"] != nil
    try #require(!finishInstall || env["MACXT_BOOT_INSTALLER"] != nil)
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
            print("BOOT FAILED at \(elapsed) s: \(error)")
            Issue.record("machine failed: \(error)")
            break
        }
        if machine.instructions == before {
            print("BOOT CPU STOPPED at \(elapsed) s")
            Issue.record("CPU stopped")
            break
        }
        if (0x0100_0000..<0x0102_0000).contains(machine.cpu.programCounter) { inROM.append(elapsed) }
        if let every = env["MACXT_BOOT_EVERY"].flatMap(Int.init), board != nil, elapsed % every == 0 {
            let main = try guestScreenText(machine, savingTo: nil).joined(separator: " | ")
            let slot = try boardScreenText(machine, savingTo: nil).joined(separator: " | ")
            print("BOOT EVERY \(elapsed) s host \(Int(ProcessInfo.processInfo.systemUptime - started)) executed \((machine.instructions - machine.idleInstructions) / 1_000_000)M board writes \(machine.bus.dimension?.board.vramWrites ?? 0) MAIN \(main.prefix(80)) BOARD \(slot.prefix(60))")
        }
        guard elapsed % 20 == 0 else { continue }
        let picture = out.map { "\($0)/\(elapsed).png" }
        let text = try board == nil ? guestScreenText(machine, savingTo: picture) : boardScreenText(machine, savingTo: picture)
        if firstFileViewer == nil, text.contains(where: { $0.contains("File Viewer") }) {
            firstFileViewer = elapsed
            print("BOOT first File Viewer at \(elapsed) device seconds")
        }
        if finishInstall, !submittedInstall, text.contains("Install NEXTSTEP"),
           text.contains("NEXTSTEP Software Packages"), text.contains("Install") {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedInstall = true
            print("BOOT submitted graphical installation at \(elapsed) device seconds")
        }
        if finishInstall, submittedInstall, !submittedRestart,
           text.contains(where: { $0.contains("NEXTSTEP has been installed successfully") }),
           text.contains(where: { $0.hasPrefix("Restart") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedRestart = true
            print("BOOT submitted installer restart at \(elapsed) device seconds")
        }
        if finishInstall, !submittedWelcome, text.contains("Select your language"),
           text.contains("Select your keyboard"), text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            submittedWelcome = true
            print("BOOT accepted welcome defaults at \(elapsed) device seconds")
        }
        if finishInstall, submittedWelcome, !confirmedWelcome,
           text.contains(where: { $0.contains("selected the English language and the USA") }),
           text.contains(where: { $0.hasPrefix("OK") }) {
            try machine.bus.key(0x2A, down: true)
            releaseReturn = true
            confirmedWelcome = true
            print("BOOT confirmed English/USA at \(elapsed) device seconds")
        }
        #expect(machine.bus.clockSeconds - clock == elapsed)
        print(String(format: "BOOT devices %d s, clock chip +%d s, host %.0f s, executed %dM of %dM, PC $%08X",
                     elapsed, machine.bus.clockSeconds - clock, ProcessInfo.processInfo.systemUptime - started,
                     (machine.instructions - machine.idleInstructions) / 1_000_000, machine.instructions / 1_000_000,
                     machine.cpu.programCounter))
        print("BOOT in the ROM at \(inROM) s")
        print("BOOT TEXT " + text.joined(separator: " | "))
    }
    #expect(firstFileViewer != nil, "File Viewer did not appear within \(seconds) device seconds")
    for log in bootKernelLogs(machine.bus) { print("BOOT KLOG " + log) }
}

func bootKernelLogs(_ bus: NeXTBus) -> [String] {
    [0x1FF_E100, 0x3FF_E100, 0x7FF_E100].compactMap { base in
        let indices = (base..<base + 0x100C).compactMap { bus.ramBanks.index(offset: $0) }
        guard indices.count == 0x100C else { return nil }
        let bytes = indices.map { bus.ramBytes[$0] }
        guard bytes.prefix(4).elementsEqual([0x00, 0x06, 0x30, 0x61]) else { return nil }
        return String(decoding: bytes.dropFirst(12).filter { $0 != 0 }, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ¶ ")
    }
}

@Test(arguments: MachineType.allCases)
func bootKernelLogsUseMappedRAM(board: MachineType) throws {
    let small = board.isTurbo || board.isColor ? 2 : 1
    for banks in [nil, [small, 0, small, small]] as [[Int]?] {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), machine: board, ramBankMegabytes: banks)
        var expected: [String] = []
        for base in [0x1FF_E100, 0x3FF_E100, 0x7FF_E100] where base + 0x100C <= bus.ramBytes.count {
            let header: [UInt8] = [0x00, 0x06, 0x30, 0x61]
            if bus.ramBanks.index(offset: base) == nil {
                bus.ram.replaceSubrange(base..<base + 4, with: header)
                bus.ram[base + 12] = UInt8(ascii: "X")
                continue
            }
            for (offset, byte) in header.enumerated() {
                try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(base + offset))
            }
            for (offset, byte) in "boot\nlog".utf8.enumerated() {
                try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(base + 12 + offset))
            }
            expected.append("boot ¶ log")
        }
        #expect(!expected.isEmpty)
        #expect(bootKernelLogs(bus) == expected)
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
                                  scsiTargets: [0: hd], dimensionROM: board, floppyDrive: true)
    let second = machine.bus.instructions(forMicroseconds: 1_000_000)
    let start = ProcessInfo.processInfo.systemUptime
    let seconds = try #require(Int(env["MACXT_STEPSTAT_SECONDS"] ?? "40"))
    try #require(seconds > 0)
    for _ in 1...seconds { try machine.run(instructions: second, skippingIdle: true) }
    let host = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "THROUGHPUT %@%@  %llu instructions in %.1f host s = %.1f M/s",
                 env["MACXT_STEPSTAT_TURBO"] != nil ? "turbo" : "std  ",
                 board == nil ? "    " : " +ND", UInt64(machine.instructions), host,
                 Double(machine.instructions) / host / 1e6))
}
