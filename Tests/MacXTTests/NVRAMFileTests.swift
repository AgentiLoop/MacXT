import Foundation
import NVStore
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test func machineHandsOverItsClockRAM() throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    let original = machine.bus.clockRAM
    #expect(original.count == NVStore.size && NVStore.checksumHolds(original))
    machine.bus.bootDrive = "fd"
    let changed = machine.bus.clockRAM
    let other = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    other.bus.clockRAM = changed
    #expect(other.bus.bootDrive == "fd" && other.bus.clockRAM == changed)
    other.bus.clockRAM = [1, 2, 3]
    #expect(other.bus.clockRAM == changed)
}

@MainActor @Test func nvramFileAndBridgeAreRemembered() throws {
    let domain = "MacXT-NV-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    let file = URL(fileURLWithPath: "/tmp/macxt-test.nvram")
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.nvramURL == nil && session.bridgeInterface == nil)
    session.nvramURL = file
    session.bridgeInterface = "en0"
    #expect(session.setup.nvram == file.path && session.setup.bridge == "en0")
    let reopened = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(reopened.nvramURL == file && reopened.bridgeInterface == "en0")
    let cli = EmulatorSession(arguments: ["MacXT", "--nvram", file.path, "--bridge", "en7"])
    #expect(cli.nvramURL == file && cli.bridgeInterface == "en7")
    let old = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(MachineSetup()))
    #expect(old.nvram == nil && old.bridge == nil)
}
