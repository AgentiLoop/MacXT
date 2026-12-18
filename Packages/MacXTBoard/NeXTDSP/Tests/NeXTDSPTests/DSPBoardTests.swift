import Testing
import DSP
import NeXTDMA
import NeXTDSP

/// The board's side of the DSP on its own, without a bus: what `DSPBoard` does with the SCR2
/// bytes, the BMAP enables and the DMA channel it is handed. The same particulars are checked
/// through the machine's bus in the app's tests (DSPBoardTests, DSPHostPortTests).

private let hostPort: UInt32 = 0x0200_8000

/// Starts the DSP in mode 1 and loads `program` through the host port, as the kernel does.
private func load(_ program: [UInt32], control: UInt8 = 0x90, into board: inout DSPBoard) {
    board.writeControl(0x00)
    board.writeControl(control)
    for word in program {
        for (i, shift) in [16, 8, 0].enumerated() {
            board.writeHostPort(UInt8(truncatingIfNeeded: word >> UInt32(shift)), address: hostPort + 5 + UInt32(i))
        }
    }
    board.writeHostPort(0x08, address: hostPort)   // HF0 ends the load
    board.writeHostPort(0x00, address: hostPort)
}

private struct Rig {
    var board: DSPBoard
    var dma = DMAController()
    var ram = [UInt8](repeating: 0xEE, count: 0x400)
    var interrupts: UInt32 = 0

    init(turbo: Bool = false) { board = DSPBoard(turbo: turbo, clockMHz: turbo ? 66 : 50) }

    mutating func run(microseconds: Int) {
        for _ in 0..<microseconds { board.microsecond(dma: &dma, ram: &ram, interrupts: &interrupts) }
    }

    /// Arms the DSP's DMA channel over `count` bytes of RAM from offset $100.
    mutating func armDMA(bytes count: UInt32) throws {
        func write(_ value: UInt32, _ address: UInt32) throws {
            let slot = try #require(DMAController.register(at: address))
            try dma.writeLong(value, channel: slot.channel, register: slot.register, interrupts: &interrupts)
        }
        try write(DMAController.ramBase + 0x100, 0x0200_40D0)           // next
        try write(DMAController.ramBase + 0x100 + count, 0x0200_40D4)   // limit
        try write(0x0001_0000, 0x0200_00D0)                             // enable
    }
}

@Test func hostPortIsTheEightHostRegistersWhereverInTheWindow() {
    #expect([hostPort, hostPort + 7, 0x0200_9FFD].map(DSPBoard.hostRegister) == [0, 7, 5])
    var board = DSPBoard(turbo: false, clockMHz: 50)
    // ICR, CVR, ISR (TXDE, TRDY), IVR and the data bytes at reset.
    let atReset = (0..<8).map { board.readHostPort(hostPort + 8 + UInt32($0)) }
    #expect(atReset == [0, 0x12, 0x06, 0x0F, 0, 0, 0, 0])
    board.writeHostPort(0x08, address: 0x0200_9FF8)
    let control = board.readHostPort(hostPort)
    #expect(control == 0x08)
}

@Test(arguments: [(UInt8(0x98), UInt32(0)), (0x90, 1), (0x88, 2), (0x80, 3)])
func runBitStartsTheDSPInTheModeOfTheInvertedPins(control: UInt8, mode: UInt32) {
    var board = DSPBoard(turbo: false, clockMHz: 50)
    board.writeControl(control & 0x7F)
    #expect(!board.dsp.isRunning && board.dsp.chipMode == 0)
    board.writeControl(control)
    // Mode 1 waits for its program from the host; the others run at once.
    #expect(board.dsp.chipMode == mode && board.dsp.isRunning == (mode != 1))
    board.writeControl(control | 0x60)   // the other two bits do not start it again
    #expect(board.dsp.chipMode == mode)
    board.writeControl(control & 0x7F)   // run bit clear: held in reset
    #expect(!board.dsp.isRunning && board.dsp.chipMode == 0)
}

@Test(arguments: [false, true]) func memorySwitchHasOppositeSenses(turbo: Bool) {
    var board = DSPBoard(turbo: turbo, clockMHz: turbo ? 66 : 50)
    board.memoryEnable(scr2Byte3: 0x20)
    #expect(board.dsp.memoryEnabled == turbo)
    board.memoryEnable(scr2Byte3: 0xDF)
    #expect(board.dsp.memoryEnabled == !turbo)
    board.reset(scr2Byte3: 0x20)
    #expect(board.dsp.memoryEnabled == turbo)
}

private func lines(_ board: DSPBoard, scr2: [UInt8], bmap: UInt8) -> [Bool] {
    let answer = board.cpuInterrupts(scr2: scr2, bmapEnables: bmap)
    return [answer.level3, answer.level4]
}

@Test func hostRequestReachesLevel3OrLevel4() {
    var cube = DSPBoard(turbo: false, clockMHz: 50), turbo = DSPBoard(turbo: true, clockMHz: 66)
    #expect(lines(cube, scr2: [0, 0, 0, 0x40], bmap: 0xFF) == [false, false])
    #expect(lines(turbo, scr2: [0, 0x80, 0, 0], bmap: 0xFF) == [false, false])
    // TREQ while the transmit bytes are empty: the host is asked for a word.
    cube.writeHostPort(0x02, address: hostPort)
    turbo.writeHostPort(0x02, address: hostPort)
    #expect(cube.dsp.hostInterruptPending && turbo.dsp.hostInterruptPending)
    // The other 68040 boards: level 3, or level 4 behind a BMAP enable once SCR2 says so.
    #expect(lines(cube, scr2: [0, 0, 0, 0], bmap: 0) == [true, false])
    #expect(lines(cube, scr2: [0, 0, 0, 0x40], bmap: 0x20) == [false, true])
    #expect(lines(cube, scr2: [0, 0, 0, 0x40], bmap: 0x10) == [false, false])
    #expect(lines(cube, scr2: [0, 0, 0, 0x40], bmap: 0) == [false, false])
    // Turbo boards: always level 4, with no enable.
    #expect(lines(turbo, scr2: [0, 0, 0, 0], bmap: 0) == [false, true])
    #expect(lines(turbo, scr2: [0, 0, 0, 0x40], bmap: 0) == [false, true])
    // In a DMA mode the request belongs to the DMA channel and is no interrupt.
    cube.writeHostPort(0x22, address: hostPort)
    #expect(cube.dsp.dmaPending && lines(cube, scr2: [0, 0, 0, 0], bmap: 0) == [false, false])
}

/// The DSP's second line to the CPU: SCI's TXD pin as an output, driven low.
@Test(arguments: [false, true]) func transmitPinReachesLevel4BehindItsEnable(turbo: Bool) {
    let program: [UInt32] = [
        0x08F4A1, 0x000002,   // movep #$2,x:$ffe1   port C control
        0x08F4A3, 0x000002,   // movep #$2,x:$ffe3   direction: output
        0x08F4A5, 0x000000,   // movep #$0,x:$ffe5   low
        0x0C0006,             // jmp $6
    ]
    var rig = Rig(turbo: turbo)
    load(program, into: &rig.board)
    #expect(!rig.board.dsp.transmitInterrupt)
    rig.run(microseconds: 20)
    #expect(rig.board.dsp.transmitInterrupt && !rig.board.dsp.hostInterruptPending)
    if turbo {
        #expect(lines(rig.board, scr2: [0, 0x80, 0, 0], bmap: 0) == [false, true])
        #expect(lines(rig.board, scr2: [0, 0x7F, 0, 0x40], bmap: 0xFF) == [false, false])
    } else {
        #expect(lines(rig.board, scr2: [0, 0, 0, 0x40], bmap: 0x10) == [false, true])
        #expect(lines(rig.board, scr2: [0, 0x80, 0, 0x40], bmap: 0x20) == [false, false])
        // Without the SCR2 bit only the host request is routed, to level 3.
        #expect(lines(rig.board, scr2: [0, 0x80, 0, 0], bmap: 0xFF) == [false, false])
    }
    rig.board.writeControl(0x10)
    #expect(!rig.board.dsp.transmitInterrupt)
}

// Waits for a host word, doubles it and sends it back.
private let echo: [UInt32] = [
    0x0AA980, 0x000000, // jclr #0,x:$ffe9,$0  wait HRDF
    0x54F000, 0x00FFEB, // move x:$ffeb,a1
    0x200032,           // asl a
    0x0AA981, 0x000005, // jclr #1,x:$ffe9,$5  wait HTDE
    0x547000, 0x00FFEB, // move a1,x:$ffeb
    0x0C0000,           // jmp $0
]

@Test func boardNeedsTimeOnlyWhileTheDSPWorksOrItsDMAChannelCanMove() throws {
    var rig = Rig()
    #expect(!rig.board.isActive(dmaReady: false) && !rig.board.isActive(dmaReady: true))
    load(echo, into: &rig.board)
    #expect(rig.board.isActive(dmaReady: false))
    rig.run(microseconds: 10)
    #expect(!rig.board.isActive(dmaReady: false))   // parked on the wait for the host
    for (i, byte) in [UInt8(0), 0, 0x21].enumerated() { rig.board.writeHostPort(byte, address: hostPort + 5 + UInt32(i)) }
    #expect(rig.board.isActive(dmaReady: false))    // the host's word woke it
    rig.run(microseconds: 10)
    let answer = (5...7).map { rig.board.readHostPort(hostPort + UInt32($0)) }
    #expect(answer == [0, 0, 0x42])
    // A DMA request counts only while the channel can take or give a byte.
    rig.board.writeHostPort(0x22, address: hostPort)
    rig.run(microseconds: 10)   // the write woke the DSP; it parks on its wait again
    #expect(rig.board.dsp.dmaPending)
    #expect(!rig.board.isActive(dmaReady: false) && rig.board.isActive(dmaReady: true))
}

// Sends $123456, then $ABCDEF, then waits.
private let sender: [UInt32] = [
    0x56F400, 0x123456, // move #$123456,a
    0x0AA981, 0x000002, // jclr #1,x:$ffe9,$2
    0x567000, 0x00FFEB, // move a,x:$ffeb
    0x56F400, 0xABCDEF, // move #$abcdef,a
    0x0AA981, 0x000008, // jclr #1,x:$ffe9,$8
    0x567000, 0x00FFEB, // move a,x:$ffeb
    0x0C000E,           // jmp $e
]

/// How a 24-bit word lies in memory: three bytes packed; unpacked (SCR2 byte 0 bit $20) a
/// long, padded after the word on the other 68040 boards and before it on turbo boards.
@Test(arguments: [(false, UInt8(0x90), [UInt8]([0x12, 0x34, 0x56, 0xAB, 0xCD, 0xEF])),
                  (false, 0xB0, [0x12, 0x34, 0x56, 0x00, 0xAB, 0xCD, 0xEF, 0x00]),
                  (true, 0x90, [0x12, 0x34, 0x56, 0xAB, 0xCD, 0xEF]),
                  (true, 0xB0, [0x00, 0x12, 0x34, 0x56, 0x00, 0xAB, 0xCD, 0xEF])])
func dmaFromTheDSPLaysWordsOutByBoardAndPacking(turbo: Bool, control: UInt8, expected: [UInt8]) throws {
    var rig = Rig(turbo: turbo)
    load(sender, control: control, into: &rig.board)
    try rig.armDMA(bytes: UInt32(expected.count))
    rig.board.writeHostPort(0x21, address: hostPort)   // 24-bit DMA, RREQ: DSP to host
    rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x100 + expected.count]) == expected)
    #expect(rig.ram[0xFF] == 0xEE && rig.ram[0x100 + expected.count] == 0xEE)
    #expect(!rig.dma.dspReady && rig.interrupts & 0x0010_0000 != 0)   // the block completed
}

/// Memory to the DSP: the bytes of a word go to the transmit registers high byte first.
@Test func dmaToTheDSPFeedsTheTransmitBytes() throws {
    var rig = Rig()
    rig.board.atcFrameCounts.enabled = false
    load(echo, into: &rig.board)
    rig.ram.replaceSubrange(0x100..<0x103, with: [0x00, 0x00, 0x21])
    try rig.armDMA(bytes: 3)
    rig.board.writeHostPort(0x22, address: hostPort)   // 24-bit DMA, TREQ: host to DSP
    rig.run(microseconds: 100)
    let dspReady = rig.dma.dspReady
    #expect(!dspReady)
    rig.board.writeHostPort(0x00, address: hostPort)
    let answer = (5...7).map { rig.board.readHostPort(hostPort + UInt32($0)) }
    #expect(answer == [0, 0, 0x42])
    #expect(Array(rig.ram[0x100..<0x103]) == [0x00, 0x00, 0x21])
}

/// The machine lets a DSP with no DMA armed fall behind and catch up later (BoardRegisters,
/// "an adaptive horizon"). That is only sound if a catch-up of n microseconds leaves the DSP
/// exactly where n single microseconds do, at every point: mid-computation, parked, woken.
@Test func catchingUpMatchesSingleMicroseconds() {
    catchUpMatches(counter)
    catchUpMatches(echo)
}

// Counts in R0 for ever, never parking: every clock shows.
private let counter: [UInt32] = [
    0x205800,           // move (r0)+
    0x0C0000,           // jmp $0
]

private func catchUpMatches(_ program: [UInt32]) {
    var stepped = Rig()
    load(program, into: &stepped.board)
    var caught = stepped
    for (slice, word) in [(1, UInt32(0x21)), (7, 0x7FFFFF), (13, 0x123456), (64, 0x000001)] {
        stepped.run(microseconds: slice)
        caught.board.catchUp(microseconds: slice)
        #expect(caught.board.dsp.registerBank == stepped.board.dsp.registerBank)
        #expect(caught.board.dsp.programCounter == stepped.board.dsp.programCounter)
        #expect(caught.board.dsp.parked == stepped.board.dsp.parked)
        #expect(caught.board.isActive(dmaReady: false) == stepped.board.isActive(dmaReady: false))
        for (i, shift) in [16, 8, 0].enumerated() {
            let byte = UInt8(truncatingIfNeeded: word >> UInt32(shift))
            stepped.board.writeHostPort(byte, address: hostPort + 5 + UInt32(i))
            caught.board.writeHostPort(byte, address: hostPort + 5 + UInt32(i))
        }
    }
    stepped.run(microseconds: 10)
    caught.board.catchUp(microseconds: 10)
    guard program == echo else { return }
    let reply = (5...7).map { stepped.board.readHostPort(hostPort + UInt32($0)) }
    #expect(reply == (5...7).map { caught.board.readHostPort(hostPort + UInt32($0)) })
    #expect(reply == [0, 0, 0x42])   // the first word, $21, doubled; the rest wait for the host
}
