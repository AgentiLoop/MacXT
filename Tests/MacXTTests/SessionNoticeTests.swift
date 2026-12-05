import Foundation
import Testing
@testable import MacXT

/// A ROM whose program tells the clock chip to power the machine down, the way NeXTSTEP
/// does at the end of a shutdown: chip enable, then command $B2 (write register $32) and
/// the value $40, each bit taken on the falling clock edge of SCR2 ($0200D002).
private func powerDownROM() -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    var program: [UInt8] = []
    // MOVE.B #value,$0200D002
    func write(_ value: UInt8) { program += [0x13, 0xFC, 0x00, value, 0x02, 0x00, 0xD0, 0x02] }
    write(0)
    write(1)
    for byte in [UInt8(0xB2), 0x40] {
        for bit in (0..<8).reversed() {
            let data = (byte >> UInt8(bit) & 1) << 2
            write(1 | 2 | data)
            write(1 | data)
        }
    }
    program += [0x60, 0xFE] // BRA.S to itself
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

private func temporaryFile(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-\(UUID().uuidString).rom")
    try data.write(to: url)
    return url
}

@MainActor @Test func sessionSaysSafeToQuitOnceTheGuestPowersDown() throws {
    let url = try temporaryFile(powerDownROM())
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession()
    #expect(session.notice == nil && !session.hasMachine)
    session.romURL = url
    session.start()
    #expect(session.hasMachine && session.notice == nil)
    let deadline = Date().addingTimeInterval(30)
    while session.notice == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
        session.refresh()
    }
    #expect(session.notice == "Safe to quit MacXT")
    // Start builds a new machine, which is running again until it powers down in turn.
    session.start()
    #expect(session.hasMachine && session.notice == nil)
}

@MainActor @Test func sessionSaysWhyAMachineDidNotStart() throws {
    let url = try temporaryFile(powerDownROM())
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession()
    session.romURL = url
    session.dimensionURL = url
    session.machine = .colorStation
    session.start()
    #expect(!session.hasMachine)
    #expect(session.notice == "Could not start: \(MachineError.needsCube)")
    // Without the board the same machine starts, and the message goes.
    session.dimensionURL = nil
    session.start()
    #expect(session.hasMachine && session.notice == nil)
}

@MainActor @Test func sessionInsertsAndEjectsDiscs() throws {
    let rom = try temporaryFile(powerDownROM())
    let iso = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-\(UUID().uuidString).iso")
    try Data(count: 4096).write(to: iso)
    defer { try? FileManager.default.removeItem(at: rom); try? FileManager.default.removeItem(at: iso) }
    let session = EmulatorSession()
    // Before a machine is started the disc is what the next one starts with.
    session.insert(iso, in: .cdROM)
    #expect(session.cdURL == iso && session.url(in: .cdROM) == iso && session.notice == nil)
    // What no drive could take is refused and says why; the drive keeps what it had.
    session.insert(rom.appendingPathExtension("missing"), in: .cdROM)
    #expect(session.cdURL == iso && session.notice?.hasPrefix("Could not insert") == true)
    session.romURL = rom
    session.start()
    #expect(session.hasMachine && session.notice == nil && session.cdURL == iso)
    session.insert(nil, in: .cdROM)
    #expect(session.cdURL == nil)
    session.insert(iso, in: .cdROM)
    #expect(session.cdURL == iso)
}

@MainActor @Test func sessionLeavesTheCDROMDriveOutWhenAsked() throws {
    let rom = try temporaryFile(powerDownROM())
    let iso = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-\(UUID().uuidString).iso")
    try Data(count: 4096).write(to: iso)
    defer { try? FileManager.default.removeItem(at: rom); try? FileManager.default.removeItem(at: iso) }
    let session = EmulatorSession()
    session.romURL = rom
    session.start()
    #expect(session.hasCDDrive)
    session.cdDrive = false
    session.start()
    #expect(session.hasMachine && !session.hasCDDrive)
    // A disc chosen now waits for the next start, which then has the drive for it.
    session.insert(iso, in: .cdROM)
    #expect(session.cdURL == iso && session.notice?.contains("after the next Start") == true)
    session.start()
    #expect(session.hasCDDrive && session.notice == nil)
}

@MainActor @Test func sessionInsertsAndEjectsFloppyDisks() throws {
    let rom = try temporaryFile(powerDownROM())
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-\(UUID().uuidString).img")
    try Data(count: 1_474_560).write(to: disk)
    defer { try? FileManager.default.removeItem(at: rom); try? FileManager.default.removeItem(at: disk) }
    let session = EmulatorSession()
    // A ROM image is not a floppy disk.
    session.insert(rom, in: .floppy)
    #expect(session.floppyURL == nil && session.notice?.contains("1,474,560") == true)
    session.insert(disk, in: .floppy, locked: true)
    #expect(session.floppyURL == disk && session.floppyLocked && session.notice == nil)
    session.romURL = rom
    session.start()
    #expect(session.hasMachine && session.notice == nil && session.url(in: .floppy) == disk)
    session.insert(nil, in: .floppy)
    #expect(session.floppyURL == nil && !session.floppyLocked)
    session.insert(disk, in: .floppy)
    #expect(session.floppyURL == disk && !session.floppyLocked)
}

@MainActor @Test func sessionPutsTheMachineOnTheNetworkUnlessToldNotTo() throws {
    let rom = try temporaryFile(powerDownROM())
    defer { try? FileManager.default.removeItem(at: rom) }
    let session = EmulatorSession()
    #expect(session.networkOn)
    session.romURL = rom
    session.start()
    #expect(session.hasMachine && session.hasNetwork)
    session.networkOn = false
    #expect(session.hasNetwork) // the running machine keeps what it was started with
    session.start()
    #expect(session.hasMachine && !session.hasNetwork)
}

/// The toolbar's "(esc)ape key exits mouse" is shown while the session says the mouse is
/// captured, which it hears from the view.
@MainActor @Test func sessionKnowsWhileTheMouseIsCaptured() {
    let session = EmulatorSession()
    let view = GuestView(frame: .zero, device: nil)
    #expect(!session.mouseCaptured)
    session.attach(view)
    view.onCaptureChange?(true)
    #expect(session.mouseCaptured)
    view.onCaptureChange?(false)
    #expect(!session.mouseCaptured)
}
