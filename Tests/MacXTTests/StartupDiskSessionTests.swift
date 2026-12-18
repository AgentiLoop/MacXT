import Foundation
import MC68HC68T1Clock
import StartupDisk
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func nvram(_ rtc: inout RTCSerial) throws -> [UInt8] {
    rtc.resetInterface()
    for _ in 0..<8 { _ = try rtc.exchange(false) }
    return try (0..<32).map { _ in
        var byte: UInt8 = 0
        for _ in 0..<8 { byte = (byte << 1) | (try rtc.exchange(false) ? 1 : 0) }
        return byte
    }
}

@Test(arguments: MachineType.allCases)
func startupDiskSetsOnlyTheBootDriveAndKeepsTheChecksum(board: MachineType) throws {
    var rtc = RTCSerial(rom: [UInt8](repeating: 0, count: 14), color: board.isColor, turbo: board.isTurbo)
    let initial = try nvram(&rtc)
    #expect(rtc.bootDrive == "sd")
    for disk in [StartupDisk.floppy, .cd, .floppy, .hd] {
        rtc.bootDrive = disk.bootDrive
        let bytes = try nvram(&rtc)
        #expect(Array(bytes[18..<20]) == Array(disk.bootDrive.utf8))
        for index in 0..<30 where index != 18 && index != 19 { #expect(bytes[index] == initial[index]) }
        var sum = stride(from: 0, to: 32, by: 2).reduce(0) { $0 + Int(bytes[$1]) * 256 + Int(bytes[$1 + 1]) }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        #expect(sum == 0xFFFF)
    }
}

@Test func machineForwardsTheBootDrive() throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    #expect(machine.bus.bootDrive == "sd")
    machine.bus.bootDrive = "fd"
    #expect(machine.bus.bootDrive == "fd")
}

@MainActor @Test func startupDiskComesFromTheCommandLineAndIsRemembered() throws {
    let domain = "MacXT-Startup-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    for (option, disk) in [("iso", StartupDisk.cd), ("cd", .cd), ("floppy", .floppy), ("fd", .floppy), ("hd", .hd)] {
        #expect(EmulatorSession(arguments: ["MacXT", "--startup", option]).startup == disk)
    }
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.startup == .hd)
    session.startup = .cd
    #expect(session.setup.startup == .cd && session.setup.startupSSD == nil)
    #expect(EmulatorSession(store: store, arguments: ["MacXT"]).startup == .cd)
    session.startup = .floppy
    #expect(EmulatorSession(store: store, arguments: ["MacXT"]).startup == .floppy)
    session.startup = .hd
    #expect(session.setup.startup == nil)
    #expect(EmulatorSession(store: store, arguments: ["MacXT"]).startup == .hd)
    let old = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(MachineSetup(startupSSD: true)))
    #expect(old.startup == nil && old.startupSSD == true)
}

@MainActor @Test func startupFromAnEmptyDriveIsRefused() {
    let cd = EmulatorSession(arguments: ["MacXT", "--startup", "iso", "--no-cd-drive"])
    cd.romURL = URL(fileURLWithPath: "/dev/null")
    cd.start()
    #expect(cd.notice?.contains("CD-ROM startup needs a disc") == true)
    let floppy = EmulatorSession(arguments: ["MacXT", "--startup", "floppy"])
    floppy.romURL = URL(fileURLWithPath: "/dev/null")
    floppy.start()
    #expect(floppy.notice?.contains("floppy startup needs a disk") == true)
}

@Test func bootCommandFillsTheNVRAMFieldWithItsChecksum() throws {
    var rtc = RTCSerial(rom: [UInt8](repeating: 0, count: 14))
    rtc.bootCommand = "sd -s"
    let bytes = try nvram(&rtc)
    #expect(Array(bytes[18..<30]) == Array("sd -s".utf8) + [UInt8](repeating: 0, count: 7))
    var sum = stride(from: 0, to: 32, by: 2).reduce(0) { $0 + Int(bytes[$1]) * 256 + Int(bytes[$1 + 1]) }
    while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
    #expect(sum == 0xFFFF)
    #expect(rtc.bootCommand == "sd -s" && rtc.bootDrive == "sd")
    rtc.bootCommand = "sd abcdefghi"
    #expect(rtc.bootCommand == "sd -s")
}

@MainActor @Test func bootCommandComesFromTheCommandLineAndIsRemembered() throws {
    let domain = "MacXT-BootCommand-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    #expect(EmulatorSession(arguments: ["MacXT", "--boot-command", "sd -s"]).bootCommand == "sd -s")
    #expect(EmulatorSession(arguments: ["MacXT", "--boot-command", "sd abcdefghi"]).notice?.contains("at most 11") == true)
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.bootCommand.isEmpty && session.setup.bootCommand == nil)
    session.bootCommand = "fd"
    #expect(EmulatorSession(store: store, arguments: ["MacXT"]).bootCommand == "fd")
}
