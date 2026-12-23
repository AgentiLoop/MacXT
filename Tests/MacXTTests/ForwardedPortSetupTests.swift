import Foundation
import Testing
@testable import MacXTCore

@MainActor @Test func forwardedPortsAreKeptWithTheSetup() throws {
    let cli = EmulatorSession(arguments: ["MacXT", "--forward-port", "8023:23,8021:21"])
    #expect(cli.forwardedPorts.map(\.description) == ["8023:23", "8021:21"])
    #expect(cli.setup.forwardedPorts == "8023:23 8021:21")
    let again = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(cli.setup))
    #expect(again == cli.setup)
    // A bad list is said and not taken; a setup saved before there were any has none.
    let bad = EmulatorSession(arguments: ["MacXT", "--forward-port", "8023"])
    #expect(bad.forwardedPorts.isEmpty && bad.setup.forwardedPorts == nil)
    #expect(bad.notice?.contains("8023:23") == true)
}

@MainActor @Test func windowlessRefusesPortsItCannotForward() throws {
    let rom = FileManager.default.temporaryDirectory.appending(path: "ports-\(UUID().uuidString).rom")
    try Data(count: 131_072).write(to: rom)
    defer { try? FileManager.default.removeItem(at: rom) }
    let line = ["MacXT", "--windowless", "--rom", rom.path, "--instructions", "1", "--no-cd-drive"]
    for ports in ["23", "8023:23,8023:21", "--jit"] {
        #expect(throws: Windowless.Refusal.self) { try Windowless(arguments: line + ["--forward-port", ports]) }
    }
}
