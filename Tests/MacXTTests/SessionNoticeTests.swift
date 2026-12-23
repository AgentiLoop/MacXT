import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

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
    // A running guest has to let go of its disc; this one switches itself off, and then nobody has it.
    let deadline = Date().addingTimeInterval(10)
    while session.notice == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.005)
        session.refresh()
    }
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

/// A ROM whose program makes a system call the way a program of NeXT's system does: the
/// number in D0, the two arguments on the user stack `offset` bytes above the stack
/// pointer, TRAP #4 from user mode. The trap's handler is in RAM, where a kernel is, and
/// is `handler`, by default a branch to itself. The call is made some 10,000 instructions
/// after the vector is set: a machine looks only every so often where the trap leads.
private func systemCallROM(_ number: UInt8, _ arguments: (UInt32, UInt32) = (0, 0), offset: UInt32 = 4,
                           handler: [UInt8] = [0x60, 0xFE], vectorBase: UInt32 = 0x0400_0000,
                           userStack: UInt32 = 0x0400_8000) -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    func long(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
    var program: [UInt8] = [0x20, 0x7C] + long(vectorBase) + [0x4E, 0x7B, 0x88, 0x01] // MOVEA.L #vectorBase,A0; MOVEC A0,VBR
    program += [0x23, 0xFC] + long(0x0400_0100) + long(vectorBase + 0x90) // MOVE.L #handler,vector 36
    for (index, byte) in handler.enumerated() { // MOVE.B #byte,handler
        program += [0x13, 0xFC, 0x00, byte] + long(0x0400_0100 + UInt32(index))
    }
    program += [0x20, 0x7C] + long(userStack) + [0x4E, 0x60] // MOVEA.L #userStack,A0; MOVE A0,USP
    program += [0x23, 0xFC] + long(arguments.0) + long(userStack + offset) // MOVE.L #argument,stack
    program += [0x23, 0xFC] + long(arguments.1) + long(userStack + 4 + offset)
    program += [0x22, 0x3C] + long(5000) + [0x53, 0x81, 0x66, 0xFC] // MOVE.L #5000,D1; SUBQ.L #1,D1; BNE.S to it
    program += [0x70, number, 0x46, 0xFC, 0x00, 0x00, 0x4E, 0x44] // MOVEQ #number,D0; MOVE #0,SR; TRAP #4
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    rom.replaceSubrange(0x200..<0x202, with: [0x60, 0xFE]) // BRA.S to itself
    return rom
}

@Test(arguments: MachineType.allCases)
func shutdownObserverReadsBankMirrors(board: MachineType) throws {
    let small = board.isTurbo || board.isColor ? 2 : 1
    let mirror = UInt32(small << 20)
    let base = NeXTBus.ramBase
    for (vector, stack) in [(base + mirror + 0x2000, base + 0x8000),
                            (base + 0x2000, base + mirror + 0x8000),
                            (base + mirror + 0x2000, base + 2 * mirror - 6)] {
        for (number, signal, expected): (UInt8, UInt32, Bool) in [(55, 0, true), (37, 18, true), (37, 15, false)] {
            let machine = try NeXTMachine(
                rom: systemCallROM(number, (1, signal), vectorBase: vector, userStack: stack),
                model: .m68040, machine: board, ramBankMegabytes: [small, 0, 0, 0])
            try machine.run(instructions: 20_000)
            #expect(machine.programCounter == base + 0x100)
            #expect(machine.isShuttingDown == expected)
            #expect(try machine.bus.longRead(at: vector + 0x90) == base + 0x100)
            #expect(try machine.bus.longRead(at: stack + 4) == 1)
            #expect(try machine.bus.longRead(at: stack + 8) == signal)
            try machine.reset()
            #expect(!machine.isShuttingDown)
        }
    }
}

/// The system calls a shutdown is made of say that the guest's system shuts down, others
/// do not, and a reset or the ROM running again ends it.
@Test func machineKnowsWhenTheGuestShutsDown() throws {
    func machine(_ rom: Data) throws -> NeXTMachine {
        let machine = try NeXTMachine(rom: rom, model: .m68040)
        #expect(!machine.isShuttingDown)
        try machine.run(instructions: 20_000)
        return machine
    }
    // reboot.
    let rebooting = try machine(systemCallROM(55))
    #expect(rebooting.isShuttingDown)
    try rebooting.reset()
    #expect(!rebooting.isShuttingDown)
    // kill(1, SIGTSTP), as halt begins, with the arguments where either kind of kill has them.
    #expect(try machine(systemCallROM(37, (1, 18))).isShuttingDown)
    #expect(try machine(systemCallROM(37, (1, 18), offset: 8)).isShuttingDown)
    // Another signal for init, the signal for another process, another system call.
    #expect(try !machine(systemCallROM(37, (1, 15))).isShuttingDown)
    #expect(try !machine(systemCallROM(37, (2, 18))).isShuttingDown)
    #expect(try !machine(systemCallROM(36)).isShuttingDown)
    // A kernel that goes back to the ROM, JMP $00000200, after three instructions of its own.
    let restarting = try NeXTMachine(rom: systemCallROM(55, handler: [0x4E, 0x71, 0x4E, 0x71, 0x4E, 0x71, 0x4E, 0xF9, 0x00, 0x00, 0x02, 0x00]),
                                     model: .m68040)
    var states: [Bool] = []
    for _ in 0..<20_000 {
        try restarting.run(instructions: 1)
        if restarting.isShuttingDown != (states.last ?? false) { states.append(restarting.isShuttingDown) }
    }
    #expect(states == [true, false])
}

@MainActor @Test func sessionAsksToWaitWhileTheGuestShutsDown() throws {
    let url = try temporaryFile(systemCallROM(55))
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession()
    session.romURL = url
    session.start()
    let deadline = Date().addingTimeInterval(30)
    while session.notice == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
        session.refresh()
    }
    #expect(session.notice == EmulatorSession.shutdownNotice)
    session.start()
    #expect(session.notice == nil)
}
