import Foundation
import Testing
@testable import MacXTMachine

// The clock (CLEANROOM_SPEC.md 3.1) and a device access inside a batch (3.2.5).

/// A ROM whose reset vector points at a branch to itself in the ROM's own window.
private func idleROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0x01, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x60, 0xFE, 0x4E, 0x71])
    return rom
}

@Test func the68040RunsTheRealClockAndThe68060Twice() {
    #expect(NeXTBus.clocksPerInstruction == 4)
    #expect(NeXTBus.clocksPerInstruction(model: .m68040) == 4 && NeXTBus.clocksPerInstruction(model: .m68060) == 4)
    #expect(NeXTBus.cpuFrequencyMHz(turbo: false) == 25 && NeXTBus.cpuFrequencyMHz(turbo: true) == 33)
    #expect(NeXTBus.romCPUFrequencyMHz(turbo: false) == 25 && NeXTBus.romCPUFrequencyMHz(turbo: true) == 33)
    #expect(NeXTBus.romCPUFrequencyMHz(turbo: true, model: .m68060) == 66)
    // 1000 microseconds: 6,250 instructions at 25 MHz, 8,250 at 33; the 68060 at 50 and 66
    // MHz, 12,500 and 16,500.
    #expect(NeXTBus.instructions(forMicroseconds: 1000) == 6_250)
    #expect(NeXTBus.instructions(forMicroseconds: 1000, turbo: true) == 8_250)
    #expect(NeXTBus.instructions(forMicroseconds: 1, turbo: true) == 9)   // rounded up
    #expect(NeXTBus.instructions(forMicroseconds: 1000, model: .m68060) == 12_500)
    #expect(NeXTBus.instructions(forMicroseconds: 1000, turbo: true, model: .m68060) == 16_500)
    for type in MachineType.allCases {
        #expect(type.facts.boardMHz == NeXTBus.cpuFrequencyMHz(turbo: type.isTurbo))
        #expect(type.facts.boardMHz * 2 == NeXTBus.cpuFrequencyMHz(turbo: type.isTurbo, model: .m68060))
    }
    // The DSP keeps the clocks it always had.
    #expect(NeXTBus.dspClockMHz(turbo: false) == 50 && NeXTBus.dspClockMHz(turbo: true) == 66)
}

@Test(arguments: MachineType.allCases)
func deviceTimeFollowsTheClockInUse(type: MachineType) throws {
    var bus = try NeXTBus(rom: idleROM(), machine: type)
    let full = type.isTurbo ? 33 : 25, inROM = type.isTurbo ? 33 : 25
    // A new bus has the full clock.
    #expect(bus.baseCPUFrequencyMHz == full && bus.instructionsPerSecond == full * 250_000)
    bus.useCPUClock(inROM: true)
    #expect(bus.baseCPUFrequencyMHz == inROM)
    #expect(bus.instructions(forMicroseconds: 16_000) == (16_000 * inROM + 3) / 4)
    // The full clock's instructions a second do not change with the clock in use.
    #expect(bus.instructionsPerSecond == full * 250_000)
    bus.useCPUClock(inROM: false)
    #expect(bus.baseCPUFrequencyMHz == full)
    // A machine starts on the ROM's clock, and is on it again after a reset.
    let machine = try NeXTMachine(rom: idleROM(), model: .m68040, machine: type)
    #expect(machine.bus.baseCPUFrequencyMHz == inROM)
    machine.bus.useCPUClock(inROM: false)
    try machine.reset()
    #expect(machine.bus.baseCPUFrequencyMHz == inROM)
}

@Test func machineLeavesTheROMsClockOnlyWhenTheProcessorLeavesTheROM() throws {
    // The processor stays in the ROM (a branch to itself), in supervisor state.
    let machine = try NeXTMachine(rom: idleROM(), model: .m68040)
    try machine.run(instructions: 2_500_000)
    #expect(machine.bus.baseCPUFrequencyMHz == 25)
}

/// The microseconds the event counter has counted, read as the guest reads it.
private func pendingEventCount(_ bus: inout NeXTBus) throws -> UInt32 { try bus.longRead(at: 0x0201_A000) & 0xF_FFFF }

@Test(arguments: [MachineType.cube, .cubeTurbo])
func deviceAccessInsideABatchSeesTheTimeOfItsInstruction(type: MachineType) throws {
    // One instruction at a time: the counter as the 1001st and the 1601st instructions see it.
    var stepped = try NeXTBus(rom: idleROM(), machine: type)
    for _ in 0..<1000 { try stepped.tick() }
    let countSeenSteppedAt1000 = try pendingEventCount(&stepped)
    for _ in 0..<600 { try stepped.tick() }
    let countSeenSteppedAt1600 = try pendingEventCount(&stepped)
    for _ in 0..<400 { try stepped.tick() }

    // In a batch: device time stands still until the access. The event counter changes nothing
    // when read, so reading it does not end the batch; device time stays behind, and a later
    // read in the same batch is brought up to its own instruction.
    var batched = try NeXTBus(rom: idleROM(), machine: type)
    batched.needsAttention = false
    batched.deviceTimeExact = false
    batched.runProgress(1000)
    let countSeenBatchedAt1000 = try pendingEventCount(&batched)
    #expect(!batched.deviceTimeExact && !batched.needsAttention)
    batched.runProgress(1600)
    let countSeenBatchedAt1600 = try pendingEventCount(&batched)
    #expect(!batched.deviceTimeExact && !batched.needsAttention)
    #expect(batched.sideEffectFreeDeviceReads == 8)
    // Any other device access is still the batch's last.
    _ = try batched.readByte(at: 0x0201_6004)          // hardclock control: takes back its interrupt
    #expect(batched.deviceTimeExact && batched.needsAttention)
    try batched.catchUp(instructions: 2000)

    // The interrupt status and mask, the keyboard chip's status bytes, system control register
    // 2, the optical controller, the hardclock's count and (not on turbo boards) the BMAP chip
    // read the same way; the keyboard chip's data word, which acknowledges its interrupt,
    // still ends the batch.
    var polled = try NeXTBus(rom: idleROM(), machine: type)
    polled.needsAttention = false
    polled.deviceTimeExact = false
    polled.runProgress(10)
    var polledAddresses: [UInt32] = [0x0200_7000, 0x0200_7803, 0x0200_E000, 0x0200_E002,
                                     0x0200_D000, 0x0200_D003, 0x0201_2004, 0x0201_6000, 0x0201_6001]
    if !type.isTurbo { polledAddresses += [0x020C_0034, 0x820C_0020] }
    for address in polledAddresses { _ = try polled.readByte(at: address) }
    #expect(!polled.deviceTimeExact && !polled.needsAttention)
    #expect(polled.sideEffectFreeDeviceReads == polledAddresses.count)
    _ = try polled.readByte(at: 0x0200_E008)
    #expect(polled.deviceTimeExact && polled.needsAttention)
    try polled.catchUp(instructions: 11)

    // 1000 instructions are 4000 clocks. The first microsecond is owed at clock 0 and one
    // more every 25 clocks (33 on a turbo board): 161 of them, or 122.
    #expect(countSeenSteppedAt1000 == (type.isTurbo ? 122 : 161))
    #expect(countSeenBatchedAt1000 == countSeenSteppedAt1000)
    #expect(countSeenBatchedAt1600 == countSeenSteppedAt1600)
    // The time brought forward at the accesses is not passed a second time.
    #expect(try pendingEventCount(&stepped) == pendingEventCount(&batched))
    #expect(try pendingEventCount(&stepped) == (type.isTurbo ? 243 : 321))

    // An access to memory moves no device time and ends no batch.
    var quiet = try NeXTBus(rom: idleROM(), machine: type)
    quiet.needsAttention = false
    quiet.deviceTimeExact = false
    quiet.runProgress(1000)
    try quiet.writeLong(0x1234_5678, at: NeXTBus.ramBase)
    #expect(try quiet.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
    #expect(!quiet.deviceTimeExact && !quiet.needsAttention)
    quiet.deviceTimeExact = true
    try quiet.catchUp(instructions: 1000)
    #expect(try pendingEventCount(&quiet) == (type.isTurbo ? 122 : 161))
}

@Test func resetInsideABatchIsDoneBeforeItsInstructionsOwnTime() throws {
    var bus = try NeXTBus(rom: idleROM())
    try bus.writeLong(0xFFFF_FFFF, at: 0x0200_7800)          // interrupt mask
    #expect(try bus.longRead(at: 0x0200_7800) == 0xFFFF_FFFF)
    bus.needsAttention = false
    bus.deviceTimeExact = false
    bus.runProgress(10)
    bus.resetDevices()
    // Owed, not done: the mask is as it was, and the batch is to end.
    #expect(bus.needsAttention)
    bus.deviceTimeExact = true
    #expect(try bus.longRead(at: 0x0200_7800) == 0xFFFF_FFFF)
    try bus.catchUp(instructions: 11)
    #expect(try bus.longRead(at: 0x0200_7800) == 0)
}

@Test func the68040AndThe68060AreTheModels() {
    #expect(CPUModel.allCases == [.m68040, .m68060] && CPUModel.m68060.rawValue == "68060")
    for name in ["68000", "68020", "68030", ""] { #expect(CPUModel(rawValue: name) == nil) }
    // The 68060 runs at 50 MHz and 66 MHz on Turbo boards, the 68040 at 25 and 33.
    #expect(NeXTBus.cpuFrequencyMHz(turbo: false, model: .m68060) == 50)
    #expect(NeXTBus.cpuFrequencyMHz(turbo: true, model: .m68060) == 66)
    #expect(NeXTBus.cpuFrequencyMHz(turbo: false, model: .m68040) == 25)
    #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode([CPUModel].self, from: Data(#"["68030"]"#.utf8)) }
    #expect("\(MachineError.needs68040)" == "MacXT supports only 68040 machines.")
}

@Test(arguments: CPUModel.allCases, [false, true])
func xpClockMatchesHostCPUAndSurvivesReset(model: CPUModel, turbo: Bool) throws {
    let expected = model == .m68060 ? (turbo ? 66 : 50) : (turbo ? 33 : 25)
    let machine = try NeXTMachine(rom: idleROM(), model: model, machine: turbo ? .cubeTurbo : .cube,
                                  dimensionROM: Data(repeating: 0, count: 128 * 1024))
    let dimension = try #require(machine.dimension)
    #expect(dimension.cpu.model == .n11)
    #expect(dimension.instructionsPerMicrosecond == expected)
    for afterReset in [false, true] {
        if afterReset { try machine.reset() }
        #expect(dimension.instructionsPerMicrosecond == expected && dimension.cpu.model == .n11)
        dimension.cpu[.dirbase] = 0
        dimension.cpu.pc = 0xF800_1000
        for index in 0..<(expected * 2) {
            dimension.board.writeLong(0xB000_0000, at: (0xF800_1000 + UInt32(index * 4)) ^ 4)
        }
        let started = dimension.cpu.executed
        #expect(dimension.advance(nanoseconds: 2000) == expected * 2)
        #expect(dimension.cpu.executed - started == UInt64(expected * 2))
        #expect(dimension.cpu.pc == 0xF800_1000 + UInt32(expected * 8))
    }
}
