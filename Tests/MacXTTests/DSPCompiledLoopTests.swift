import Foundation
import Testing
@testable import DSP56003
@testable import MacXTCore
@testable import MacXTMachine

/// The DSP's fast paths inside the machine. A program comes in through the host port's
/// bootstrap, its data through programmed I/O, and it then runs a nested DO loop and a
/// REP of MAC with X:Y: loads over two 32-word rings, which the phrase compiler turns into
/// native loops, before sending the two accumulators back. Nothing looks at the DSP while
/// it computes, so the board lets it fall behind by the adaptive horizon (up to 64
/// microseconds), and the CPU sees its host interrupt up to that much late. The same run
/// with the phrase compiler off, and with the Score off (the interpreter alone), must end
/// the same way and raise the interrupt at the same microsecond: the fast paths change no
/// timing.

private func dspROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private let hostPort: UInt32 = 0x0200_8000
private let innerCount = 4095, outerCount = 10   // the DO loop: A
private let repeatCount = 255, repeatLoops = 200  // the REP: B

private let filterProgram: [UInt32] = [
    0x300000,           // 00 move #0,r0
    0x340000,           // 01 move #0,r4
    0x051FA0,           // 02 movec #31,m0          rings of 32
    0x051FA4,           // 03 movec #31,m4
    0x062080, 0x00000F, // 04 do #32,$f             32 x and y words from the host
    0x0AA980, 0x000006, // 06 jclr #0,x:$ffe9,$6
    0x54F000, 0x00FFEB, // 08 move x:$ffeb,a1
    0x545800,           // 0a move a1,x:(r0)+
    0x0AA980, 0x00000B, // 0b jclr #0,x:$ffe9,$b
    0x54F000, 0x00FFEB, // 0d move x:$ffeb,a1
    0x5C5C00,           // 0f move a1,y:(r4)+
    0x200013,           // 10 clr a
    0x20001B,           // 11 clr b
    0xF09800,           // 12 move x:(r0)+,x0 y:(r4)+,y0
    0x060A80, 0x000018, // 13 do #10,$18
    0x06FF8F, 0x000017, // 15 do #4095,$17
    0xF098D2,           // 17 mac x0,y0,a x:(r0)+,x0 y:(r4)+,y0
    0x000000,           // 18 nop
    0x06C880, 0x00001D, // 19 do #200,$1d
    0x06FFA0,           // 1b rep #255
    0xF098DA,           // 1c mac x0,y0,b x:(r0)+,x0 y:(r4)+,y0
    0x000000,           // 1d nop
    0x0AA981, 0x00001E, // 1e jclr #1,x:$ffe9,$1e   then A1, A0, B1, B0 to the host
    0x547000, 0x00FFEB, // 20 move a1,x:$ffeb
    0x0AA981, 0x000022, // 22 jclr #1,x:$ffe9,$22
    0x507000, 0x00FFEB, // 24 move a0,x:$ffeb
    0x0AA981, 0x000026, // 26 jclr #1,x:$ffe9,$26
    0x557000, 0x00FFEB, // 28 move b1,x:$ffeb
    0x0AA981, 0x00002A, // 2a jclr #1,x:$ffe9,$2a
    0x517000, 0x00FFEB, // 2c move b0,x:$ffeb
    0x0C002E,           // 2e jmp $2e
]

private let xData: [UInt32] = (0..<32).map { UInt32(0x100 + 37 * $0) }
private let yData: [UInt32] = (0..<32).map { UInt32(0x7FF - 29 * $0) }

/// The two accumulators as 48-bit integers (A1:A0): each MAC adds 2xy, products taken in
/// ring order, A's first and B's after them. Small data, so nothing reaches A2.
private func expectedSums() -> (a: Int64, b: Int64) {
    let macs = innerCount * outerCount, repeats = repeatCount * repeatLoops
    func product(_ i: Int) -> Int64 { 2 * Int64(xData[i % 32]) * Int64(yData[i % 32]) }
    let a = (0..<macs).reduce(Int64(0)) { $0 + product($1) }
    let b = (macs..<(macs + repeats)).reduce(Int64(0)) { $0 + product($1) }
    return (a, b)
}

private struct Run: Equatable {
    var replyStep = 0        // two-microsecond steps until the CPU saw the first reply
    var words: [UInt32] = []
    var registers: RegisterBank?
}

/// Two microseconds of device time exactly (25 instructions at 50 MHz, 4 clocks each).
private let step = 25

private func isr(_ bus: inout NeXTBus) throws -> UInt8 { try bus.readByte(at: hostPort + 2) }

private func send(_ word: UInt32, on bus: inout NeXTBus) throws {
    while try isr(&bus) & 0x02 == 0 { try bus.advance(instructions: step) }   // TXDE
    for (i, shift) in [16, 8, 0].enumerated() {
        try bus.writeByte(UInt8(truncatingIfNeeded: word >> UInt32(shift)), at: hostPort + 5 + UInt32(i))
    }
}

private func receive(on bus: inout NeXTBus) throws -> UInt32 {
    while try isr(&bus) & 0x01 == 0 { try bus.advance(instructions: step) }   // RXDF
    return try bus.longRead(at: hostPort + 4) & 0xFF_FFFF
}

/// `polled`: the host reads the ISR every step, which brings the DSP up to date each time,
/// so the reply is seen within a step of being sent. Otherwise only the interrupt line is
/// watched, which the board lets fall behind.
private func run(score: Bool, phraseCompiler: Bool, polled: Bool) throws -> (run: Run, horizon: Int, compiled: Int) {
    var bus = try NeXTBus(rom: dspROM(), model: .m68040)
    bus.setDSPFastPaths(score: score, phraseCompiler: phraseCompiler)
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x40, at: 0x0200_D003)  // the DSP's interrupt let through, as the kernel does
    try bus.writeByte(0x20, at: 0x020C_000C)
    try bus.writeByte(0x00, at: 0x0200_D000)  // reset
    try bus.writeByte(0x90, at: 0x0200_D000)  // start in mode 1: bootstrap from the host port
    for word in filterProgram { try send(word, on: &bus) }
    try bus.writeByte(0x08, at: hostPort)     // HF0 ends the load
    try bus.writeByte(0x01, at: hostPort)     // RREQ: interrupt when a word is ready
    for k in 0..<32 {
        try send(xData[k], on: &bus)
        try send(yData[k], on: &bus)
    }
    var result = Run(), horizon = 0
    while true {
        try bus.advance(instructions: step)
        result.replyStep += 1
        horizon = max(horizon, bus.dspHorizon)
        if polled ? try isr(&bus) & 0x01 != 0 : bus.interruptLevel == 4 { break }
        guard result.replyStep < 100_000 else { Issue.record("no reply"); break }
    }
    for _ in 0..<4 { result.words.append(try receive(on: &bus)) }
    result.registers = bus.dspBoard.dsp.registerBank
    return (result, horizon, bus.dspBoard.dsp.compiledWords)
}

@Test func dspCompiledLoopsRunInTheMachineAsTheInterpreter() throws {
    let compiled = try run(score: true, phraseCompiler: true, polled: false)
    let played = try run(score: true, phraseCompiler: false, polled: false)
    let interpreted = try run(score: false, phraseCompiler: false, polled: false)
    let polled = try run(score: true, phraseCompiler: true, polled: true)

    let (a, b) = expectedSums()
    let words = compiled.run.words
    #expect(words == [UInt32(a >> 24), UInt32(a & 0xFF_FFFF), UInt32(b >> 24), UInt32(b & 0xFF_FFFF)])
    #expect(compiled.run.registers?[DSP56K.m0] == 31)

    #expect(compiled.run == interpreted.run, "native loops against the interpreter alone")
    #expect(played.run == interpreted.run, "the Swift phrase player against the interpreter alone")
    #expect(compiled.compiled > (innerCount - 1) * outerCount, "native code ran \(compiled.compiled) words")
    #expect(played.compiled == 0 && interpreted.compiled == 0)

    // Left alone, the DSP ran in slices up to the horizon's limit, and the CPU saw the
    // reply no more than that late (64 microseconds: 32 steps, plus the step it fell in).
    #expect(compiled.horizon == BoardRegisters.dspHorizonLimit)
    #expect(interpreted.horizon == BoardRegisters.dspHorizonLimit)
    let lateBy = compiled.run.replyStep - polled.run.replyStep
    #expect(lateBy >= 0 && lateBy <= BoardRegisters.dspHorizonLimit / 2 + 1, "seen \(2 * lateBy) us late")
    #expect(polled.run.words == words)
}
