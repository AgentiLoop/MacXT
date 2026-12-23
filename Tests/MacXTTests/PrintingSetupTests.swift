import Foundation
import PostScriptPrinting
import Testing
@testable import MacXTCore

@MainActor @Test func whereTheGuestPrintsToIsKept() throws {
    let session = EmulatorSession(arguments: ["MacXT"])
    #expect(session.printing == nil && session.setup.printing == nil)
    let folder = URL(fileURLWithPath: "/tmp/NeXT prints", isDirectory: true)
    let cli = EmulatorSession(arguments: ["MacXT", "--print-folder", folder.path])
    #expect(cli.printing == .folder(folder) && cli.printFolder == folder)
    let again = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(cli.setup))
    session.setup = again
    #expect(session.printing == .folder(folder))
    let laser = EmulatorSession(arguments: ["MacXT", "--printer", "Laser_1"])
    #expect(laser.printing == .printer("Laser_1") && laser.printFolder == nil && laser.setup.printing == "printer:Laser_1")
}

@MainActor @Test func aWindowlessGuestPrintsOnlyIntoAFolder() throws {
    let rom = FileManager.default.temporaryDirectory.appending(path: "print-\(UUID().uuidString).rom")
    try Data(count: 131_072).write(to: rom)
    defer { try? FileManager.default.removeItem(at: rom) }
    let line = ["MacXT", "--windowless", "--rom", rom.path, "--instructions", "1", "--no-cd-drive"]
    #expect(try Windowless(arguments: line).machine.network == nil)
    #expect(try Windowless(arguments: line + ["--print-folder", "/tmp/x"]).machine.network != nil)
    #expect(throws: Windowless.Refusal.self) { try Windowless(arguments: line + ["--print-folder", "--jit"]) }
}
