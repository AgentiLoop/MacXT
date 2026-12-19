import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// The board's side of the DSP through the machine's bus, for the particulars no Motorola
/// manual covers: what the SCR2 bits do and how the DSP's memory is switched. They rest on
/// NeXT's kernel and documentation (NeXTDSP's CLEANROOM_SPEC.md). The processor's own
/// behaviour is `DSPTests`; the host port and the DMA layout are `DSPHostPortTests`.

private func dspROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private func bootDSP(_ program: [UInt32], scr2Byte0: UInt8, on bus: inout NeXTBus) throws {
    try bus.writeByte(0x00, at: 0x0200_D000)
    try bus.writeByte(scr2Byte0, at: 0x0200_D000)   // start, mode 1, plus the bits under test
    for word in program {
        for (i, shift) in [16, 8, 0].enumerated() {
            try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: 0x0200_8005 + UInt32(i))
        }
    }
    try bus.writeByte(0x08, at: 0x0200_8000)        // HF0 ends the load
    try bus.writeByte(0x00, at: 0x0200_8000)
}

/// A program that sends words to the host for ever, with an IRQB handler at the vector
/// (P:$000A — IRQB is interrupt 5 of UM Table 8-2, and the vector is twice the number)
/// that sets HF2 and HF3 in the HCR. The host sees those two flags in the ISR, which the
/// DMA stream does not disturb.
private let irqbProgram: [UInt32] = {
    var program = [UInt32](repeating: 0, count: 0x20)
    program[0x00] = 0x0C0010                            // jmp $10
    program[0x0A] = 0x08F4A8; program[0x0B] = 0x000018  // movep #$18,x:$ffe8  HF2|HF3
    program[0x10] = 0x08F4BF; program[0x11] = 0x000018  // movep #$18,x:$ffff  IRQB at IPL 2
    program[0x12] = 0x00FCB8                            // andi #$fc,mr        mask to 0
    program[0x13] = 0x56F400; program[0x14] = 0x123456  // move #$123456,a
    program[0x15] = 0x0AA981; program[0x16] = 0x000015  // jclr #1,x:$ffe9,$15 wait for HTDE
    program[0x17] = 0x567000; program[0x18] = 0x00FFEB  // move a,x:$ffeb      send it
    program[0x19] = 0x0C0015                            // jmp $15
    return program
}()

/// SCR2 byte 0 bit $40 ("DSPblock"), which the kernel sets for the driver's simple DMA
/// protocol, is kept and does nothing to the DSP: NeXT's own program for that protocol has
/// no IRQB handler. The handler here sets the two host flags, so the test can tell that it
/// did not run when a DMA block completed.
@Test(arguments: [true, false]) func dspBlockBitDoesNotInterruptTheDSP(enabled: Bool) throws {
    let buffer = NeXTBus.ramBase + 0x1000
    var bus = try NeXTBus(rom: dspROM(), model: .m68040)
    try bus.writeLong(.max, at: 0x0200_7800)
    try bootDSP(irqbProgram, scr2Byte0: enabled ? 0xD0 : 0x90, on: &bus)
    try bus.writeLong(buffer, at: 0x0200_40D0)       // next
    try bus.writeLong(buffer + 6, at: 0x0200_40D4)   // limit: two 24-bit words
    try bus.writeLong(0x0001_0000, at: 0x0200_00D0)  // enable
    try bus.writeByte(0x21, at: 0x0200_8000)         // 24-bit DMA, RREQ: DSP to host

    try bus.advance(instructions: bus.instructions(forMicroseconds: 400))
    #expect(try bus.longRead(at: 0x0200_00D0) & 0x0800_0000 != 0, "the block completed")
    let flags = try bus.readByte(at: 0x0200_8002) & 0x18
    #expect(flags == 0, "HF2 and HF3 say whether the IRQB handler ran")
}

/// SCR2 byte 3 bit $20 switches the DSP's private memory, and the sense is opposite on
/// the two kinds of 68040 board: set, it is on on a turbo board ("DSPmemen" in the ROM
/// monitor's table) and off on the others (the kernel's dsp_dev_reset_chip).
@Test(arguments: [MachineType.cube, .cubeTurbo])
func dspExternalMemorySwitchHasOppositeSenses(board: MachineType) throws {
    // Writes $ABCDEF to x:$3000 — inside the private memory — and reports what reads back.
    var program = [UInt32](repeating: 0, count: 0x20)
    program[0x00] = 0x56F400; program[0x01] = 0xABCDEF  // move #$abcdef,a
    program[0x02] = 0x567000; program[0x03] = 0x003000  // move a,x:$3000
    program[0x04] = 0x56F000; program[0x05] = 0x003000  // move x:$3000,a
    program[0x06] = 0x0AA981; program[0x07] = 0x000006  // jclr #1,x:$ffe9,$6
    program[0x08] = 0x567000; program[0x09] = 0x00FFEB  // move a,x:$ffeb
    program[0x0A] = 0x0C000A                            // jmp $a

    func readBack(scr2Byte3: UInt8) throws -> UInt32 {
        var bus = try NeXTBus(rom: dspROM(), model: .m68040, machine: board)
        try bus.writeLong(.max, at: 0x0200_7800)
        try bus.writeByte(scr2Byte3, at: 0x0200_D003)
        try bootDSP(program, scr2Byte0: 0x90, on: &bus)
        try bus.advance(instructions: bus.instructions(forMicroseconds: 200))
        return try bus.longRead(at: 0x0200_8004) & 0xFF_FFFF
    }

    let withBitSet = try readBack(scr2Byte3: 0x20)
    let withBitClear = try readBack(scr2Byte3: 0x00)
    #expect(withBitSet == 0xABCDEF || withBitClear == 0xABCDEF, "one of the two reaches memory")
    if board.isTurbo {
        #expect(withBitSet == 0xABCDEF, "a turbo board enables the memory with the bit set")
    } else {
        #expect(withBitClear == 0xABCDEF, "the other 68040 boards enable it with the bit clear")
    }
}

/// A running DSP held the 68040 to one-microsecond batches. Once its program waits for the
/// host (an instruction that jumps to itself and changes nothing) it parks and no longer
/// does; a word from the host wakes it, and its answer is the same as before.
@Test func dspWaitingForTheHostNoLongerLimitsQuietTime() throws {
    let echo: [UInt32] = [
        0x0AA980, 0x000000, // jclr #0,x:$ffe9,$0  wait HRDF
        0x54F000, 0x00FFEB, // move x:$ffeb,a1
        0x200032,           // asl a
        0x0AA981, 0x000005, // jclr #1,x:$ffe9,$5  wait HTDE
        0x547000, 0x00FFEB, // move a1,x:$ffeb
        0x0C0000,           // jmp $0
    ]
    var bus = try NeXTBus(rom: dspROM(), model: .m68040)
    try bootDSP(echo, scr2Byte0: 0x90, on: &bus)
    #expect(bus.quietInstructionCount() < 100)  // running: one microsecond at a time
    for _ in 0..<100 { try bus.tick() }
    #expect(bus.quietInstructionCount() > 1000)  // parked on the wait
    for (i, byte) in [UInt8(0), 0, 0x21].enumerated() { try bus.writeByte(byte, at: 0x0200_8005 + UInt32(i)) }
    #expect(bus.quietInstructionCount() < 100)  // the host word woke it
    for _ in 0..<100 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_8002) & 1 == 1)  // RXDF: an answer is there
    let answer = try (5...7).map { try bus.readByte(at: 0x0200_8000 + UInt32($0)) }
    #expect(answer == [0, 0, 0x42])
}
