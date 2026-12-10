import Foundation
import Testing
@testable import MacXT

private func dspROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

// The host port's reset values, every eight bytes; ISR and data bytes are read-only.
@Test(arguments: CPUModel.allCases) func dspHostPortResetValues(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    for base: UInt32 in [0x0200_8000, 0x0200_8008, 0x0200_9FF8] {
        #expect(try bus.readLong(at: base) == 0x0012_060F)
        #expect(try bus.readLong(at: base + 4) == 0)
    }
    try bus.writeByte(0xFF, at: 0x0200_8002)
    #expect(try bus.readByte(at: 0x0200_8002) == 0x06)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_A000) }
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_7FFF) }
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

// Programmed I/O through the bus, with HREQ as the level 3 interrupt (level 4 with SCR2 bit $40).
@Test(arguments: [CPUModel.m68030, .m68040], MachineSpeed.allCases)
func dspRunsOnTheBus(model: CPUModel, speed: MachineSpeed) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model, speed: speed)
    // The DSP gets the same 32 microseconds for each reply, independent of CPU speed.
    let replyBudget = NeXTBus.instructions(forMicroseconds: 32, speed: speed)
    try bus.writeLong(.max, at: 0x0200_7800)
    try bootDSP(echoProgram, on: &bus)
    try bus.writeByte(0x01, at: 0x0200_8000) // RREQ: interrupt when a word is ready
    for word: UInt32 in [0x123456, 0x200001] {
        for (i, shift) in [16, 8, 0].enumerated() {
            try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: 0x0200_8005 + UInt32(i))
        }
        #expect(bus.interruptLevel == 0)
        try bus.advance(instructions: replyBudget)
        #expect(bus.interruptLevel == 3)
        #expect(try bus.readByte(at: 0x0200_8002) & 0x81 == 0x81)
        let back = try bus.readLong(at: 0x0200_8004) & 0xFF_FFFF
        #expect(back == (word << 1) & 0xFF_FFFF)
        #expect(bus.interruptLevel == 0)
    }
    try bus.writeByte(0x40, at: 0x0200_D003)
    if model == .m68040 { try bus.writeByte(0x20, at: 0x020C_000C) } // BMAP HREQ enable
    for (i, byte) in [UInt8(0), 0, 1].enumerated() { try bus.writeByte(byte, at: 0x0200_8005 + UInt32(i)) }
    try bus.advance(instructions: replyBudget)
    #expect(bus.interruptLevel == 4)
    #expect(try bus.readLong(at: 0x0200_8004) & 0xFF_FFFF == 2)
    #expect(bus.interruptLevel == 0)
}

// DSP-to-memory DMA in 2-byte mode: the program sends three words, DMA packs their low
// 16 bits into memory, and the channel completes with its interrupt.
@Test(arguments: MachineSpeed.allCases, MachineType.allCases)
func dspDMAToMemory(speed: MachineSpeed, board: MachineType) throws {
    let program: [UInt32] = [
        0x56F400, 0x001234, // move #$001234,a
        0x0AA981, 0x000002, // jclr #1,x:$ffe9,$2
        0x567000, 0x00FFEB, // move a,x:$ffeb
        0x200032,           // asl a (next word doubled)
        0x0C0002,           // jmp $2
    ]
    let buffer = NeXTBus.ramBase + 0x1000
    func preparedBus(speed: MachineSpeed) throws -> NeXTBus {
        var bus = try NeXTBus(rom: dspROM(), model: .m68040, machine: board, speed: speed)
        try bus.writeLong(.max, at: 0x0200_7800)
        try bootDSP(program, on: &bus)
        try bus.writeLong(buffer, at: 0x0200_40D0)      // next
        try bus.writeLong(buffer + 6, at: 0x0200_40D4)  // limit
        try bus.writeLong(0x0001_0000, at: 0x0200_00D0) // enable
        try bus.writeByte(0x41, at: 0x0200_8000)        // 2-byte DMA, RREQ
        return bus
    }
    var bus = try preparedBus(speed: speed)
    var reference = try preparedBus(speed: .normal)
    // Four microseconds is exactly 25 non-Turbo or 33 Turbo baseline instructions.
    let referenceBudget = reference.instructions(forMicroseconds: 4)
    let acceleratedBudget = bus.instructions(forMicroseconds: 4)
    #expect(referenceBudget == (board.isTurbo ? 33 : 25))
    #expect(acceleratedBudget == referenceBudget * speed.rawValue)
    // Compare batched accelerated execution against individual normal-speed ticks
    // throughout the transfer, not just the completed buffer after a long wait.
    for _ in 0..<80 {
        for _ in 0..<referenceBudget { try reference.tick() }
        try bus.advance(instructions: acceleratedBudget)
        for address: UInt32 in [0x0200_40D0, 0x0200_00D0, 0x0200_7000, 0x0200_8000, buffer] {
            #expect(try bus.readLong(at: address) == reference.readLong(at: address))
        }
        #expect(try bus.readWord(at: buffer + 4) == reference.readWord(at: buffer + 4))
        #expect(bus.interruptLevel == reference.interruptLevel)
    }
    #expect(try bus.readLong(at: buffer) == 0x1234_2468)
    #expect(try bus.readWord(at: buffer + 4) == 0x48D0)
    #expect(try bus.readLong(at: 0x0200_00D0) & 0x0900_0000 == 0x0800_0000) // complete, disabled
    #expect(try bus.readLong(at: 0x0200_7000) & 0x0010_0000 != 0)
}

// The DSP control bits of SCR2 change only DSP state.
@Test(arguments: CPUModel.allCases) func scr2DSPBitsLatchWithoutSideEffects(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    try bus.writeLong(.max, at: 0x0200_7800)
    for (lane, value): (UInt32, UInt8) in [(0, 0x80), (0, 0xF8), (0, 0x18), (3, 0x20), (3, 0x60), (3, 0xE0), (3, 0)] {
        try bus.writeByte(value, at: 0x0200_D000 + lane)
        #expect(try bus.readByte(at: 0x0200_D000 + lane) == value)
        #expect(try bus.readLong(at: 0x0200_7000) == 0)
        #expect(bus.interruptLevel == 0)
    }
    try bus.writeByte(0x83, at: 0x0200_D000) // DSP start alongside both software interrupts
    #expect(try bus.readLong(at: 0x0200_7000) == 3)
    try bus.writeLong(0x00FF_08A0, at: 0x0200_D000) // the NeXTSTEP 3.3 kernel's write
    #expect(try bus.readLong(at: 0x0200_D000) & 0xFFFF_00FF == 0x00FF_00A0)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    bus.resetDevices()
    #expect(try bus.readLong(at: 0x0200_D000) == 0)
}

// Unpacked DMA (SCR2 byte 0 bit $20): a 24-bit word occupies a longword of memory, with the
// padding byte first on turbo boards and last on the others. Not from documentation: the
// layout MacXT uses, pinned here. The DSP sends $123456 then $ABCDEF.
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
    try bus.advance(instructions: bus.instructions(forMicroseconds: 200))
    let expected: UInt32 = board.isTurbo ? 0x0012_3456 : 0x1234_5600
    let expected2: UInt32 = board.isTurbo ? 0x00AB_CDEF : 0xABCD_EF00
    #expect(try bus.readLong(at: buffer) == expected)
    #expect(try bus.readLong(at: buffer + 4) == expected2)
    #expect(try bus.readLong(at: 0x0200_00D0) & 0x0800_0000 != 0) // complete
}
