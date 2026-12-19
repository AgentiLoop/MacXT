import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func dspROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

// The host port's reset values in its eight bytes; ISR and data bytes are read-only.
@Test(arguments: CPUModel.allCases) func dspHostPortResetValues(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    #expect(try bus.longRead(at: 0x0200_8000) == 0x0012_060F)
    #expect(try bus.longRead(at: 0x0200_8004) == 0)
    try bus.writeByte(0xFF, at: 0x0200_8002)
    #expect(try bus.readByte(at: 0x0200_8002) == 0x06)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // Eight registers, once.
    for address: UInt32 in [0x0200_8008, 0x0200_9FF8, 0x0200_A000, 0x0200_7FFF] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
    }
}

@Test func dspHostPortMirroredOn68040() throws {
    var bus = try NeXTBus(rom: dspROM(), model: .m68040)
    try bus.writeByte(0x08, at: 0x0210_8000) // the kernel's first host-port write
    #expect(try bus.readByte(at: 0x0200_8000) == 0x08)
    #expect(try bus.readByte(at: 0x0210_8002) == 0x06)
}

// Waits for a host word, doubles it and sends it back.
private let echoProgram: [UInt32] = [
    0x0AA980, 0x000000, 0x54F000, 0x00FFEB, 0x200032,
    0x0AA981, 0x000005, 0x547000, 0x00FFEB, 0x0C0000,
]

private func bootDSP(_ program: [UInt32], on bus: inout NeXTBus) throws {
    try bus.writeByte(0x00, at: 0x0200_D000)  // reset
    try bus.writeByte(0x90, at: 0x0200_D000)  // start in mode 1 (pin A low, B high)
    for word in program {
        for (i, shift) in [16, 8, 0].enumerated() {
            try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: 0x0200_8005 + UInt32(i))
        }
    }
    try bus.writeByte(0x08, at: 0x0200_8000) // HF0 ends the load
    try bus.writeByte(0x00, at: 0x0200_8000)
}

// Programmed I/O through the bus, with HREQ as the DSP's level 4 interrupt once the kernel's
// two enables of a board that is not turbo are set (SCR2 bit 6 and BMAP byte 12 bit 5).
@Test(arguments: [CPUModel.m68040])
func dspRunsOnTheBus(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    // The DSP gets the same 32 microseconds for each reply, independent of CPU speed.
    let replyBudget = NeXTBus.instructions(forMicroseconds: 32)
    try bus.writeLong(.max, at: 0x0200_7800)
    try bootDSP(echoProgram, on: &bus)
    try bus.writeByte(0x01, at: 0x0200_8000) // RREQ: interrupt when a word is ready
    // Not enabled: the word is there, and the CPU is not asked.
    for (i, byte) in [UInt8(0x12), 0x34, 0x56].enumerated() { try bus.writeByte(byte, at: 0x0200_8005 + UInt32(i)) }
    try bus.advance(instructions: replyBudget)
    #expect(try bus.readByte(at: 0x0200_8002) & 0x81 == 0x81)
    #expect(bus.interruptLevel == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeByte(0x40, at: 0x0200_D003)
    #expect(bus.interruptLevel == 0)
    try bus.writeByte(0x20, at: 0x020C_000C)
    #expect(bus.interruptLevel == 4)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x4000)
    #expect(try bus.longRead(at: 0x0200_8004) & 0xFF_FFFF == 0x2468AC)
    #expect(bus.interruptLevel == 0)
    for word: UInt32 in [0x000001, 0x200001] {
        for (i, shift) in [16, 8, 0].enumerated() {
            try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: 0x0200_8005 + UInt32(i))
        }
        #expect(bus.interruptLevel == 0)
        try bus.advance(instructions: replyBudget)
        #expect(bus.interruptLevel == 4)
        let back = try bus.longRead(at: 0x0200_8004) & 0xFF_FFFF
        #expect(back == (word << 1) & 0xFF_FFFF)
        #expect(bus.interruptLevel == 0)
    }
}

// DSP-to-memory DMA in 2-byte mode: the program sends three words, DMA packs their low
// 16 bits into memory, and the channel completes with its interrupt.
@Test(arguments: MachineType.allCases)
func dspDMAToMemory(board: MachineType) throws {
    let program: [UInt32] = [
        0x56F400, 0x001234, // move #$001234,a
        0x0AA981, 0x000002, // jclr #1,x:$ffe9,$2
        0x567000, 0x00FFEB, // move a,x:$ffeb
        0x200032,           // asl a (next word doubled)
        0x0C0002,           // jmp $2
    ]
    let buffer = NeXTBus.ramBase + 0x1000
    func preparedBus() throws -> NeXTBus {
        var bus = try NeXTBus(rom: dspROM(), model: .m68040, machine: board)
        try bus.writeLong(.max, at: 0x0200_7800)
        try bootDSP(program, on: &bus)
        try bus.writeLong(buffer, at: 0x0200_40D0)      // next
        try bus.writeLong(buffer + 6, at: 0x0200_40D4)  // limit
        try bus.writeLong(0x0001_0000, at: 0x0200_00D0) // enable
        try bus.writeByte(0x41, at: 0x0200_8000)        // 2-byte DMA, RREQ
        return bus
    }
    var bus = try preparedBus()
    var reference = try preparedBus()
    // Four microseconds is exactly 50 non-Turbo or 66 Turbo instructions.
    let budget = reference.instructions(forMicroseconds: 4)
    #expect(budget == (NeXTBus.cpuFrequencyMHz(turbo: board.isTurbo)))
    // Compare batched execution against individual ticks throughout the transfer,
    // not just the completed buffer after a long wait.
    for _ in 0..<80 {
        for _ in 0..<budget { try reference.tick() }
        try bus.advance(instructions: budget)
        for address: UInt32 in [0x0200_40D0, 0x0200_00D0, 0x0200_7000, 0x0200_8000, buffer] {
            #expect(try bus.longRead(at: address) == reference.longRead(at: address))
        }
        #expect(try bus.readWord(at: buffer + 4) == reference.readWord(at: buffer + 4))
        #expect(bus.interruptLevel == reference.interruptLevel)
    }
    #expect(try bus.longRead(at: buffer) == 0x1234_2468)
    #expect(try bus.readWord(at: buffer + 4) == 0x48D0)
    #expect(try bus.longRead(at: 0x0200_00D0) & 0x0900_0000 == 0x0800_0000) // complete, disabled
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0010_0000 != 0)
}

// The DSP control bits of SCR2 change only DSP state.
@Test(arguments: CPUModel.allCases) func scr2DSPBitsLatchWithoutSideEffects(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    try bus.writeLong(.max, at: 0x0200_7800)
    for (lane, value): (UInt32, UInt8) in [(0, 0x80), (0, 0xF8), (0, 0x18), (3, 0x20), (3, 0x60), (3, 0xE0), (3, 0)] {
        try bus.writeByte(value, at: 0x0200_D000 + lane)
        #expect(try bus.readByte(at: 0x0200_D000 + lane) == value)
        #expect(try bus.longRead(at: 0x0200_7000) == 0)
        #expect(bus.interruptLevel == 0)
    }
    try bus.writeByte(0x83, at: 0x0200_D000) // DSP start alongside both software interrupts
    #expect(try bus.longRead(at: 0x0200_7000) == 3)
    try bus.writeLong(0x00FF_08A0, at: 0x0200_D000) // the NeXTSTEP 3.3 kernel's write
    #expect(try bus.longRead(at: 0x0200_D000) & 0xFFFF_00FF == 0x00FF_00A0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0200_D000) == 0)
}

// Unpacked DMA (SCR2 byte 0 bit $20, "DSPunpk", with the port's 24-bit mode): NeXT's
// DSP_MODE32, "3 bytes per element, right-justified in 4". On a board that is not turbo
// NeXT's kernel calls it broken, and the machine stops there rather than guess how.
// The DSP sends $123456 then $ABCDEF.
@Test(arguments: [MachineType.cube, .cubeTurbo])
func dspUnpackedDMALayout(board: MachineType) throws {
    let program: [UInt32] = [
        0x56F400, 0x123456, // move #$123456,a
        0x0AA981, 0x000002, // jclr #1,x:$ffe9,$2
        0x567000, 0x00FFEB, // move a,x:$ffeb
        0x56F400, 0xABCDEF, // move #$abcdef,a
        0x0AA981, 0x000008, // jclr #1,x:$ffe9,$8
        0x567000, 0x00FFEB, // move a,x:$ffeb
        0x0C000E,           // jmp $e
    ]
    let buffer = NeXTBus.ramBase + 0x1000
    var bus = try NeXTBus(rom: dspROM(), model: .m68040, machine: board)
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x00, at: 0x0200_D000)
    try bus.writeByte(0xB0, at: 0x0200_D000) // start, mode 1, unpacked DMA
    for word in program {
        for (i, shift) in [16, 8, 0].enumerated() {
            try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: 0x0200_8005 + UInt32(i))
        }
    }
    try bus.writeByte(0x28, at: 0x0200_8000) // HF0 ends the load; 24-bit DMA mode
    try bus.writeLong(buffer, at: 0x0200_40D0)      // next
    try bus.writeLong(buffer + 8, at: 0x0200_40D4)  // limit
    try bus.writeLong(0x0001_0000, at: 0x0200_00D0) // enable
    try bus.writeByte(0x21, at: 0x0200_8000)        // 24-bit DMA, RREQ: DSP to host
    guard board.isTurbo else {
        #expect(throws: (any Error).self) { try bus.advance(instructions: bus.instructions(forMicroseconds: 200)) }
        return
    }
    try bus.advance(instructions: bus.instructions(forMicroseconds: 200))
    #expect(try bus.longRead(at: buffer) == 0x0012_3456)
    #expect(try bus.longRead(at: buffer + 4) == 0x00AB_CDEF)
    #expect(try bus.longRead(at: 0x0200_00D0) & 0x0800_0000 != 0) // complete
}
