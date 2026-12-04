import Testing
@testable import MacXT

private func send(_ word: UInt32, to dsp: inout DSP56001) {
    dsp.writeHost(UInt8(truncatingIfNeeded: word >> 16), register: 5)
    dsp.writeHost(UInt8(truncatingIfNeeded: word >> 8), register: 6)
    dsp.writeHost(UInt8(truncatingIfNeeded: word), register: 7)
}

private func receive(from dsp: inout DSP56001) -> UInt32 {
    UInt32(dsp.readHost(5)) << 16 | UInt32(dsp.readHost(6)) << 8 | UInt32(dsp.readHost(7))
}

/// Mode 1 start, the program through the host port, then HF0 to end the load early.
private func boot(_ program: [UInt32]) -> DSP56001 {
    var dsp = DSP56001()
    dsp.start(mode: 1)
    for word in program { send(word, to: &dsp) }
    dsp.writeHost(0x08, register: 0)
    return dsp
}

// Waits for a host word, doubles it (ASL A) and sends it back, forever.
private let echoProgram: [UInt32] = [
    0x0AA980, 0x000000, // jclr #0,x:$ffe9,$0     wait HRDF
    0x54F000, 0x00FFEB, // move x:$ffeb,a1
    0x200032,           // asl a
    0x0AA981, 0x000005, // jclr #1,x:$ffe9,$5     wait HTDE
    0x547000, 0x00FFEB, // move a1,x:$ffeb
    0x0C0000,           // jmp $0
]

@Test func dspHostBootstrapAndEcho() {
    var dsp = boot(echoProgram)
    #expect(dsp.running)
    #expect(dsp.programWord(2) == 0x54F000)
    #expect(dsp.registers[DSP56001.r0] == UInt32(echoProgram.count))
    #expect(dsp.readHost(2) & 1 == 0) // nothing to read yet
    for word: UInt32 in [0x123456, 0x000001, 0x3FFFFF] {
        dsp.writeHost(0, register: 0) // HF0 low again
        send(word, to: &dsp)
        dsp.run(clocks: 200)
        #expect(dsp.readHost(2) & 1 == 1)
        #expect(receive(from: &dsp) == (word << 1) & 0xFF_FFFF)
        #expect(dsp.readHost(2) & 1 == 0)
    }
}

@Test func dspHostRequestFollowsICR() {
    var dsp = boot(echoProgram)
    #expect(!dsp.hostInterrupt)
    dsp.writeHost(0x01, register: 0) // RREQ
    send(0x000010, to: &dsp)
    dsp.run(clocks: 200)
    #expect(dsp.hostInterrupt)
    #expect(receive(from: &dsp) == 0x20)
    #expect(!dsp.hostInterrupt)
    dsp.writeHost(0x21, register: 0) // RREQ in 3-byte DMA mode: a DMA request instead
    send(0x000011, to: &dsp)
    dsp.run(clocks: 200)
    #expect(dsp.dmaRequest && !dsp.hostInterrupt)
    #expect(dsp.dmaMode == 1 && dsp.dmaDirection == 1)
}

// Multiply-accumulate and a DO loop: sum of i*i for x0 = 1...4 (fractional products),
// then the 24-bit result to the host.
@Test func dspMultiplyAccumulateInLoop() {
    // X0 = $000001 each pass, incremented through A? Use immediates: x0 = $400000 (0.5).
    let program: [UInt32] = [
        0x200013,           // clr a
        0x44F400, 0x400000, // move #$400000,x0
        0x060380, 0x000005, // do #3,$5 (loop body ends at $4)
        0x200082,           // mac +x0,x0,a  (0.25 each pass)
        0x0AA981, 0x000006, // jclr #1,x:$ffe9,$6
        0x547000, 0x00FFEB, // move a1,x:$ffeb
        0x0C000A,           // jmp $a (stay)
    ]
    var dsp = boot(program)
    dsp.run(clocks: 400)
    #expect(receive(from: &dsp) == 0x600000) // 3 × 0.25 = 0.75
}

@Test func dspHostCommandRunsVector() {
    // Host command vector $24 (command $12): sets x:0 = 1 via a long interrupt, RTI.
    var program = [UInt32](repeating: 0, count: 0x40)
    program[0] = 0x08F4A8; program[1] = 0x000004 // movep #$000004,x:$ffe8   HCIE
    program[2] = 0x08F4BF; program[3] = 0x000C00 // movep #$000c00,x:$ffff   host IPL 2
    program[4] = 0x0C0004                        // jmp $4
    program[0x24] = 0x0D0030                     // jsr $30
    program[0x30] = 0x56F400; program[0x31] = 0x123456 // move #$123456,a
    program[0x32] = 0x567000; program[0x33] = 0x000000 // move a,x:$0000
    program[0x34] = 0x000004                     // rti
    var dsp = boot(program)
    dsp.run(clocks: 100)
    dsp.writeHost(0x92, register: 1)
    #expect(dsp.readHost(1) & 0x80 != 0)
    dsp.run(clocks: 200)
    #expect(dsp.readHost(1) & 0x80 == 0)
    #expect(dsp.readMemory(DSP56001.spaceX, 0) == 0x123456)
    #expect(dsp.pc == 4)
}

// ASR keeps the sign of a negative accumulator; 24-bit absolute addresses wrap to 16 bits;
// x: above $8000 is the upper half of the expansion memory, shared with p:.
@Test func dspShiftAddressWrapAndMemoryImages() {
    var dsp = DSP56001(externalWords: 32768)
    dsp.memoryEnabled = true
    let program: [UInt32] = [
        0x56F400, 0x800000, // move #$800000,a
        0x200022,           // asr a
        0x44F400, 0xABCDEF, // move #$abcdef,x0
        0x447000, 0x010010, // move x0,x:$010010   (x:$0010)
        0x447000, 0x00A800, // move x0,x:$a800     (external, image 2)
        0x0C0009,           // jmp $9
    ]
    for (address, word) in program.enumerated() { dsp.writeMemory(DSP56001.spaceP, UInt32(address), word) }
    dsp.start(mode: 0)
    dsp.run(clocks: 100)
    #expect(dsp.registers[DSP56001.a2] == 0xFF && dsp.registers[DSP56001.a1] == 0xC0_0000)
    #expect(dsp.readMemory(DSP56001.spaceX, 0x10) == 0xABCDEF)
    #expect(dsp.programWord(0x6800) == 0xABCDEF)
    #expect(dsp.readMemory(DSP56001.spaceY, 0xA800) == 0)
}

@Test(arguments: [UInt32(0x0007), 0x0010, 0x00FF, 0x0100, 0x6E06, 0x6602])
func dspATCFrameHeaderThrough16BitHostTransfer(_ word: UInt32) {
    // The guest decoder treats words <= $FF as end-of-stream before masking
    // the exponent. Clearing TXH must not fabricate a frame-length byte.
    let program: [UInt32] = [
        0x0AA980, 0x000000, // jclr #0,x:$ffe9,$0
        0x56F000, 0x00FFEB, // move x:$ffeb,a
        0x44F400, 0x0000FF, // move #$ff,x0
        0x200045,           // cmp x0,a
        0x0AF0AF, 0x00000B, // jle $b
        0x0C0009,           // accepted: jmp $9
        0x000000,
        0x0C000B,           // end-of-stream: jmp $b
    ]
    var dsp = boot(program)
    dsp.writeHost(0, register: 5)
    dsp.writeHost(0x42, register: 0) // TREQ, 16-bit DMA
    #expect(dsp.dmaMode == 2 && dsp.dmaDirection == 2)
    #expect(dsp.dmaRequest)
    dsp.writeHost(UInt8(truncatingIfNeeded: word >> 8), register: 6)
    dsp.writeHost(UInt8(truncatingIfNeeded: word), register: 7)
    dsp.run(clocks: 200)
    #expect(dsp.registers[DSP56001.a1] == word)
    #expect(dsp.registers[DSP56001.a2] == 0)
    #expect(dsp.pc == (word <= 0xFF ? 0x0B : 0x09))
}
