import Foundation
import MC68HC68T1Clock
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore

private func bootNVRAM(_ rtc: inout RTCSerial) throws -> [UInt8] {
    rtc.resetInterface()
    for _ in 0..<8 { _ = try rtc.exchange(false) }
    return try (0..<32).map { _ in
        var byte: UInt8 = 0
        for _ in 0..<8 { byte = (byte << 1) | (try rtc.exchange(false) ? 1 : 0) }
        return byte
    }
}

@Test(arguments: MachineType.allCases)
func bootModePreservesNVRAMAndChecksum(board: MachineType) throws {
    var rtc = RTCSerial(rom: [UInt8](repeating: 0, count: 14), color: board.isColor, turbo: board.isTurbo)
    let initial = try bootNVRAM(&rtc)
    #expect(rtc.verboseBoot)
    for verbose in [false, true, false] {
        rtc.verboseBoot = verbose
        rtc.reset()
        #expect(rtc.verboseBoot == verbose)
        let bytes = try bootNVRAM(&rtc)
        for index in 0..<30 where index != 14 { #expect(bytes[index] == initial[index]) }
        #expect(bytes[14] == (verbose ? 0x0B : 0x03))
        var sum = stride(from: 0, to: 32, by: 2).reduce(0) { $0 + Int(bytes[$1]) * 256 + Int(bytes[$1 + 1]) }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        #expect(sum == 0xFFFF)
    }
}

@Test @MainActor func bootModePersistsAndRestoresLegacyDefault() throws {
    let domain = "MacXTBootModeTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.verboseBoot)
    session.verboseBoot = false
    #expect(store.last?.setup.verboseBoot == false)
    let restored = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(!restored.verboseBoot)
    session.save(named: "Graphical")
    session.verboseBoot = true
    session.select(try #require(store.machines.first))
    #expect(!session.verboseBoot)
    let legacy = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(MachineSetup()))
    #expect(legacy.verboseBoot == nil)
    session.setup = legacy
    #expect(session.verboseBoot)
}

@Test(arguments: MachineType.allCases)
func bootModeSurvivesMachineReset(board: MachineType) throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 0, 0x10, 0, 0, 0, 0, 0x20])
    let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board)
    for verbose in [false, true] {
        machine.bus.verboseBoot = verbose
        try machine.reset()
        #expect(machine.bus.verboseBoot == verbose)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_MODE_HD"] != nil), arguments: [false, true])
func bootModeRealBoot(verbose: Bool) throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_BOOT_MODE_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-mode-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let rom = URL(fileURLWithPath: try #require(env["MACXT_BOOT_MODE_ROM"]))
    var target = try SCSITarget(writableDisk: disk)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let turbo = env["MACXT_BOOT_MODE_TURBO"] != nil
    let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: .m68040,
                                  machine: MachineType(color: false, turbo: turbo),
                                  screen: env["MACXT_BOOT_MODE_WIDE"] == nil ? .standard : .init(width: 1920, height: 1080),
                                  scsiTargets: [0: target], floppyDrive: true)
    let ssd = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-mode-ssd-\(UUID().uuidString).img")
    defer { try? FileManager.default.removeItem(at: ssd) }
    if let source = env["MACXT_BOOT_MODE_SSD"] {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: ssd)
        machine.bus.pvBlock = try PVBlockDevice(url: ssd)
    }
    let network = UserNetwork()
    machine.bus.network = network
    machine.bus.networkSpeed = 1000
    defer { network.stop() }
    machine.bus.verboseBoot = verbose
    machine.bootROMAtNormalSpeed = true
    var desktop = false
    let deadline = Date().addingTimeInterval(240)
    var previous = ""
    while Date() < deadline && machine.instructions < 2_000_000_000 {
        try machine.run(instructions: 10_000_000, skippingIdle: true)
        let text = try guestScreenText(machine).joined(separator: " | ")
        if text != previous {
            print("BOOT MODE \(verbose ? "verbose" : "graphical") \(machine.instructions): \(text)")
            previous = text
        }
        if machine.instructions % 100_000_000 == 0 {
            print("BOOT STATE \(verbose) \(machine.instructions) PC \(String(machine.cpu.programCounter, radix: 16)) PV read \(machine.bus.pvBlock?.readBytes ?? 0) write \(machine.bus.pvBlock?.writeBytes ?? 0)")
        }
        if text.contains("File Viewer") { desktop = true; break }
    }
    #expect(desktop, "The selected boot mode did not reach File Viewer")
}
