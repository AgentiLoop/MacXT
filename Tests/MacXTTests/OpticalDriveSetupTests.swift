import Foundation
import NeXTOpticalController
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func scratch(_ name: String, bytes: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
    try Data(count: bytes).write(to: url)
    return url
}

@MainActor @Test func theOpticalDriveIsKeptWithTheSetup() throws {
    let disk = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).img")
    try SessionDiskActions.createBlankOptical(at: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let session = EmulatorSession(arguments: ["MacXT", "--optical", disk.path, "--optical-locked"])
    #expect(session.opticalURL?.path == disk.path && session.opticalLocked && session.fitsOpticalDrive)
    let again = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(session.setup))
    #expect(again == session.setup && again.optical == disk.path && again.opticalLocked == true && again.opticalDrive == nil)
    // Ejecting it leaves no drive unless one is wanted, and only the NeXTcube has any.
    session.insert(nil, in: .optical)
    #expect(session.opticalURL == nil && !session.opticalLocked && !session.fitsOpticalDrive)
    session.opticalDrive = true
    #expect(session.fitsOpticalDrive)
    session.machine = .colorStation
    #expect(!session.fitsOpticalDrive)
    #expect(MachineSetup().opticalDrive == nil)
}

@MainActor @Test func onlyWholeOpticalDisksAreTaken() throws {
    let small = try scratch("small.img", bytes: 1_474_560)
    defer { try? FileManager.default.removeItem(at: small) }
    #expect(throws: SessionDiskActions.NotAnOpticalDisk.self) { try SessionDiskActions.media(at: small, for: .optical) }
    let session = EmulatorSession(arguments: ["MacXT"])
    session.insert(small, in: .optical)
    #expect(session.opticalURL == nil && session.notice?.contains("optical") == true)
}

@MainActor @Test func theMachineHasTheDriveOnlyIfAskedAndOnlyTheCube() throws {
    let rom = Data(count: 131_072)
    #expect(try NeXTMachine(rom: rom, model: .m68040).hasMedia(in: .optical) == nil)
    #expect(try NeXTMachine(rom: rom, model: .m68040, opticalDrive: true).hasMedia(in: .optical) == false)
    for other in MachineType.allCases where other != .cube {
        #expect(try NeXTMachine(rom: rom, model: .m68040, machine: other, opticalDrive: true).hasMedia(in: .optical) == nil)
    }
    let file = try scratch("rom", bytes: 131_072)
    defer { try? FileManager.default.removeItem(at: file) }
    let line = ["MacXT", "--windowless", "--rom", file.path, "--instructions", "1", "--no-cd-drive", "--optical-drive"]
    #expect(try Windowless(arguments: line).machine.hasMedia(in: .optical) == false)
    #expect(throws: Windowless.Refusal.self) { try Windowless(arguments: line + ["--turbo"]) }
}

/// The drive's interrupt is a level on the line NeXT calls I_DISK.
@Test func theDriveInterruptsThroughTheBoard() throws {
    var rom = [UInt8](repeating: 0, count: 131_072)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    var bus = try NeXTBus(rom: Data(rom), opticalDrive: true)
    let chip: UInt32 = 0x0201_2000
    func disk(_ bus: inout NeXTBus) throws -> Bool { try bus.longRead(at: 0x0200_7000) & 0x2000 != 0 }
    #expect(try bus.readByte(at: chip + 4) == 0x01 && !disk(&bus))
    try bus.writeByte(0x01, at: chip + 5)
    #expect(try disk(&bus))
    // An order: the drive is at work, then ready again, with no more than time passing.
    try bus.writeByte(0x20, at: chip + 8)
    try bus.writeByte(0x00, at: chip + 9)
    #expect(try !disk(&bus))
    try bus.advance(instructions: 200)
    #expect(try !disk(&bus))                    // it has an answer to be fetched
    try bus.writeByte(0x20, at: chip + 7)
    #expect(try disk(&bus) && bus.readByte(at: chip + 8) == 0x42)
    try bus.writeByte(0x00, at: chip + 5)
    #expect(try !disk(&bus))
}
