import Testing
import DSP56003
import NeXTDMA
import NeXTDSP

/// The board's side of the DSP on its own, without a bus, driven as NeXT's kernel drives it
/// (CLEANROOM_SPEC.md, Part 4): dsp_dev_reset_chip, the routine that enables and disables
/// the DSP's interrupt, and the start of a DMA transfer. The same particulars are checked
/// through the machine's bus in the app's tests (DSPBoardTests, DSPHostPortTests).

private let hostPortBase: UInt32 = 0x0200_8000

/// System control register 2 as the kernel changes it, a bit at a time, with the BMAP byte
/// of a board that is not turbo beside it.
private struct Rig {
    var board: DSPBoard
    let turbo: Bool
    var scr2: UInt32 = 0
    var bmap: UInt8 = 0
    var dma = DMAController()
    var ram = [UInt8](repeating: 0xEE, count: 0x400)
    var interrupts: UInt32 = 0

    init(turbo: Bool = false) {
        self.turbo = turbo
        board = DSPBoard(turbo: turbo, clockMHz: turbo ? 66 : 50)
        board.memoryEnable(scr2Byte3: 0)
    }

    mutating func set(_ bits: UInt32) { write(scr2 | bits) }
    mutating func clear(_ bits: UInt32) { write(scr2 & ~bits) }
    private mutating func write(_ value: UInt32) {
        let changed = scr2 ^ value
        scr2 = value
        if changed & 0xFF00_0000 != 0 { board.writeControl(UInt8(value >> 24)) }
        if changed & 0xFF != 0 { board.memoryEnable(scr2Byte3: UInt8(value & 0xFF)) }
    }
    var bytes: [UInt8] { [UInt8(scr2 >> 24), UInt8(scr2 >> 16 & 0xFF), UInt8(scr2 >> 8 & 0xFF), UInt8(scr2 & 0xFF)] }
    var asksCPU: Bool { board.interruptsCPU(scr2: bytes, bmap: bmap) }

    /// dsp_dev_reset_chip: the DSP's five bits cleared, the memory switched off, DSPb set, the
    /// reset let go, DSPb cleared, the memory switched on, the port's control register cleared.
    mutating func kernelReset() {
        clear(0xF800_0000)
        if turbo { clear(0x20) } else { set(0x20) }
        set(0x1000_0000)
        set(0x8000_0000)
        clear(0x1000_0000)
        if turbo { set(0x20) } else { clear(0x20) }
        board.writeHostPort(0, register: 0)
    }

    /// The kernel's routine at $04090DF8.
    mutating func kernelInterrupt(enabled: Bool) {
        guard !turbo else { return }
        if enabled { set(0x40); bmap |= 0x20 } else { clear(0x40); bmap &= ~0x20 }
    }

    /// The chip's bootstrap from the host: the program's words through the three transmit
    /// bytes, ended by HF0.
    mutating func load(_ program: [UInt32]) {
        kernelReset()
        for word in program { send(word) }
        board.writeHostPort(0x08, register: 0)
        board.writeHostPort(0x00, register: 0)
    }

    mutating func send(_ word: UInt32) {
        for (i, shift) in [16, 8, 0].enumerated() {
            board.writeHostPort(UInt8(truncatingIfNeeded: word >> UInt32(shift)), register: 5 + i)
        }
    }
    mutating func receive() -> [UInt8] { (5...7).map { board.readHostPort($0) } }

    mutating func run(microseconds: Int) throws {
        for _ in 0..<microseconds { try board.microsecond(dma: &dma, ram: &ram, interrupts: &interrupts) }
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

/// A word of the DSP's memory as the DSP reads it.
private func word(_ board: DSPBoard, _ space: Int, _ address: UInt32) -> UInt32 {
    var dsp = board.dsp
    return dsp.readWord(space, address)
}

@Test func hostPortIsEightRegisters() {
    #expect([hostPortBase, hostPortBase + 7].map(DSPBoard.hostRegister) == [0, 7])
    #expect(DSPBoard.hostRegister(hostPortBase + 8) == nil)
    #expect(DSPBoard.hostRegister(hostPortBase - 1) == nil)
    #expect(DSPBoard.hostRegister(0x0200_9FFD) == nil)
    var board = DSPBoard(turbo: false, clockMHz: 50)
    // ICR, CVR, ISR (TXDE, TRDY), IVR and the data bytes at reset (User's Manual, section 10).
    let atReset = (0..<8).map { board.readHostPort($0) }
    #expect(atReset == [0, 0x12, 0x06, 0x0F, 0, 0, 0, 0])
    board.writeHostPort(0x08, register: 0)
    let control = board.readHostPort(0)
    #expect(control == 0x08)
}

// The kernel lets the reset go with DSPb set and DSPa clear and then sends a program through
// the host port: the chip's mode 1, MODA high and MODB low. So a set bit pulls its pin low.
@Test(arguments: [false, true]) func theKernelsResetLeavesTheChipWaitingForItsProgram(turbo: Bool) throws {
    var rig = Rig(turbo: turbo)
    rig.kernelReset()
    #expect(rig.board.dsp.chipMode == 1 && !rig.board.dsp.isRunning)
    #expect(rig.board.dsp.memoryEnabled)
    #expect(rig.scr2 == (turbo ? 0x8000_0020 : 0x8000_0000))
    rig.load(echo)
    #expect(rig.board.dsp.isRunning)
    try rig.run(microseconds: 10)
    rig.send(0x000021)
    try rig.run(microseconds: 10)
    let reply = rig.receive()
    #expect(reply == [0, 0, 0x42])
    rig.clear(0x8000_0000)
    #expect(!rig.board.dsp.isRunning && rig.board.dsp.chipMode == 0)
}

@Test(arguments: [(UInt8(0x98), UInt32(0)), (0x90, 1), (0x88, 2), (0x80, 3)])
func theChipLeavesResetInTheModeOfItsTwoPins(control: UInt8, mode: UInt32) {
    var board = DSPBoard(turbo: false, clockMHz: 50)
    board.writeControl(control & 0x7F)
    #expect(!board.dsp.isRunning && board.dsp.chipMode == 0)
    board.writeControl(control)
    // Mode 1 waits for its program from the host; the others run at once.
    #expect(board.dsp.chipMode == mode && board.dsp.isRunning == (mode != 1))
    board.writeControl(control | 0x60)   // DSPblock and DSPunpk do not start it again
    #expect(board.dsp.chipMode == mode)
    board.writeControl(control & 0x7F)   // held in reset
    #expect(!board.dsp.isRunning && board.dsp.chipMode == 0)
}

// "DSPmemen" on a turbo board: set, the memory is on. The kernel uses the bit the other way
// round on the other boards. "Booting the DSP clears neither external memory nor on-chip data
// memory": what the memory holds is there again after the kernel's reset.
@Test(arguments: [false, true]) func memorySwitchBySenseOfTheBoardAndItsContentsKept(turbo: Bool) throws {
    let writer: [UInt32] = [
        0x56F400, 0x123456, // move #$123456,a
        0x567000, 0x002345, // move a,x:$2345
        0x56F400, 0xABCDEF, // move #$abcdef,a
        0x567000, 0x003FFF, // move a,x:$3fff
        0x0C0008,           // jmp $8
    ]
    var rig = Rig(turbo: turbo)
    rig.load(writer)
    #expect(rig.board.dsp.memoryEnabled)
    try rig.run(microseconds: 20)
    // NeXT's "Details of the DSP": 8K words, the three spaces on one memory in image 1;
    // in image 2 x and y have 4K each and p lies over both.
    #expect(word(rig.board, DSP56K.xMemory, 0x2345) == 0x123456 && word(rig.board, DSP56K.yMemory, 0x2345) == 0x123456)
    #expect(word(rig.board, DSP56K.pMemory, 0x2345) == 0x123456 && word(rig.board, DSP56K.pMemory, 0xA345) == 0x123456)
    #expect(word(rig.board, DSP56K.xMemory, 0xAFFF) == 0xABCDEF && word(rig.board, DSP56K.yMemory, 0xA345) == 0x123456)
    if turbo { rig.clear(0x20) } else { rig.set(0x20) }
    #expect(!rig.board.dsp.memoryEnabled)
    #expect(word(rig.board, DSP56K.pMemory, 0x2345) == 0)
    rig.kernelReset()
    #expect(word(rig.board, DSP56K.pMemory, 0x2345) == 0x123456 && word(rig.board, DSP56K.pMemory, 0x3FFF) == 0xABCDEF)
    rig.board.reset(scr2Byte3: turbo ? 0 : 0x20)
    #expect(!rig.board.dsp.memoryEnabled)
}

// The kernel's routine: on a board that is not turbo it sets bit 6 of the register and bit 5
// of BMAP byte 12 to let the DSP's interrupt through and clears both to stop it; on a turbo
// board it does nothing.
@Test(arguments: [false, true]) func hostRequestAsksTheCPUAsTheKernelEnablesIt(turbo: Bool) {
    var rig = Rig(turbo: turbo)
    rig.kernelReset()
    rig.kernelInterrupt(enabled: true)
    #expect(!rig.asksCPU)
    // TREQ while the transmit bytes are empty: the host is asked for a word.
    rig.board.writeHostPort(0x02, register: 0)
    #expect(rig.board.dsp.hostInterruptPending && rig.asksCPU)
    rig.kernelInterrupt(enabled: false)
    #expect(rig.asksCPU == turbo)
    if !turbo {
        // Either bit alone is not enough.
        rig.set(0x40)
        #expect(!rig.asksCPU)
        rig.clear(0x40); rig.bmap = 0x20
        #expect(!rig.asksCPU)
    }
    rig.kernelInterrupt(enabled: true)
    // In a DMA mode the request belongs to the DMA channel and is no interrupt.
    rig.board.writeHostPort(0x22, register: 0)
    #expect(rig.board.dsp.dmaPending && !rig.asksCPU)
}

/// The DSP's second way to ask: its TXD pin as an output, driven low. The kernel lets it
/// through with "DSPtxdint" on a turbo board and with bit 4 of the BMAP byte on the others.
@Test(arguments: [false, true]) func transmitPinAsksTheCPUBehindItsEnable(turbo: Bool) throws {
    let program: [UInt32] = [
        0x08F4A1, 0x000000,   // movep #$0,x:$ffe1   port C control: TXD is general-purpose I/O
        0x08F4A3, 0x000002,   // movep #$2,x:$ffe3   direction: output
        0x08F4A5, 0x000000,   // movep #$0,x:$ffe5   low
        0x0C0006,             // jmp $6
    ]
    var rig = Rig(turbo: turbo)
    rig.load(program)
    #expect(!rig.board.dsp.transmitInterrupt)
    try rig.run(microseconds: 20)
    #expect(rig.board.dsp.transmitInterrupt && !rig.board.dsp.hostInterruptPending)
    #expect(!rig.asksCPU)
    if turbo { rig.set(0x0080_0000) } else { rig.bmap |= 0x10 }
    #expect(rig.asksCPU)
    if turbo { rig.clear(0x0080_0000) } else { rig.bmap &= ~0x10 }
    #expect(!rig.asksCPU)
    // The other board's enable does nothing here.
    if turbo { rig.bmap = 0xFF } else { rig.set(0x0080_0000) }
    #expect(!rig.asksCPU)
    rig.clear(0x8000_0000)
    #expect(!rig.board.dsp.transmitInterrupt)
}

/// `--dsp56003`: the host's bootstrap still works, with the DSP56003's memory and data ROM.
@Test func nativeDSP56003BootsFromTheHost() throws {
    var rig = Rig(turbo: false)
    rig.board.nativeDSP56003 = true
    rig.load(echo)
    #expect(rig.board.dsp.isRunning && rig.board.dsp.chipMode == 0)
    try rig.run(microseconds: 5)
    #expect(rig.board.fault == nil)
    rig.clear(0x8000_0000)
    rig.board.nativeDSP56003 = false
    rig.load(echo)
    #expect(rig.board.dsp.chipMode == 2)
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
    rig.load(echo)
    #expect(rig.board.isActive(dmaReady: false))
    try rig.run(microseconds: 10)
    #expect(!rig.board.isActive(dmaReady: false))   // parked on the wait for the host
    rig.send(0x000021)
    #expect(rig.board.isActive(dmaReady: false))    // the host's word woke it
    try rig.run(microseconds: 10)
    let reply = rig.receive()
    #expect(reply == [0, 0, 0x42])
    // A DMA request counts only while the channel can take or give a byte.
    rig.board.writeHostPort(0x22, register: 0)
    try rig.run(microseconds: 10)   // the write woke the DSP; it parks on its wait again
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

/// The start of a DMA transfer as the kernel makes it ($040908BC): the port's mode bits for
/// the element's size (8 bits $60, 16 bits $40, 24 bits $20), TREQ or RREQ for the direction,
/// and for its 32-bit mode "DSPunpk" with the 24-bit mode.
/// The chip's three DMA modes lay a word out in three, two or one bytes, high byte first
/// (User's Manual, section 10).
@Test(arguments: [UInt8(0x21), 0x41, 0x61], [false, true])
func dmaFromTheDSPInTheChipsThreeModes(icr: UInt8, turbo: Bool) throws {
    let layouts: [UInt8: [UInt8]] = [0x21: [0x12, 0x34, 0x56, 0xAB, 0xCD, 0xEF], 0x41: [0x34, 0x56, 0xCD, 0xEF], 0x61: [0x56, 0xEF]]
    let expected = try #require(layouts[icr])
    var rig = Rig(turbo: turbo)
    rig.load(sender)
    try rig.armDMA(bytes: UInt32(expected.count))
    rig.board.writeHostPort(icr, register: 0)
    try rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x100 + expected.count]) == expected)
    #expect(rig.ram[0xFF] == 0xEE && rig.ram[0x100 + expected.count] == 0xEE)
    let busy = rig.dma.dspReady
    #expect(!busy && rig.interrupts & 0x0010_0000 != 0)   // the block completed
}

/// NeXT's DSP_MODE32: "3 bytes per element, right-justified in 4".
@Test func unpackedWordsOnATurboBoardAreRightJustifiedInFour() throws {
    var rig = Rig(turbo: true)
    rig.load(sender)
    rig.set(0x2000_0000)
    try rig.armDMA(bytes: 8)
    rig.board.writeHostPort(0x21, register: 0)
    try rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x108]) == [0x00, 0x12, 0x34, 0x56, 0x00, 0xAB, 0xCD, 0xEF])
    let busy = rig.dma.dspReady
    #expect(!busy)

    // To the DSP the first byte of each four is dropped.
    var back = Rig(turbo: true)
    back.board.atcFrameCounts.enabled = false
    back.load(echo)
    back.set(0x2000_0000)
    back.ram.replaceSubrange(0x100..<0x104, with: [0x99, 0x00, 0x00, 0x21])
    try back.armDMA(bytes: 4)
    back.board.writeHostPort(0x22, register: 0)
    try back.run(microseconds: 100)
    let backBusy = back.dma.dspReady
    #expect(!backBusy)
    back.board.writeHostPort(0x00, register: 0)
    let backReply = back.receive()
    #expect(backReply == [0, 0, 0x42])
}

/// "Attempt to use broken 32-bit unpacked DSP DMA", says the kernel on the other boards: how
/// it is broken there is not known, and the transfer is refused.
@Test func unpackedDMAIsRefusedOnABoardThatIsNotTurbo() throws {
    var rig = Rig()
    rig.load(sender)
    rig.set(0x2000_0000)
    try rig.armDMA(bytes: 8)
    rig.board.writeHostPort(0x21, register: 0)
    #expect(throws: DSPBoard.Unsupported.self) { try rig.run(microseconds: 100) }
}

/// The kernel sets "DSPunpk" with the 24-bit mode only and leaves it standing for a 16-bit or
/// 8-bit transfer after it; "DSPblock" it sets for the driver's simple DMA protocol. Neither
/// changes a 16-bit transfer.
@Test(arguments: [false, true]) func theOtherBitsLeaveA16BitTransferAlone(turbo: Bool) throws {
    var rig = Rig(turbo: turbo)
    rig.load(sender)
    rig.set(0x6000_0000)
    try rig.armDMA(bytes: 4)
    rig.board.writeHostPort(0x41, register: 0)
    try rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x104]) == [0x34, 0x56, 0xCD, 0xEF])
    let busy = rig.dma.dspReady
    #expect(!busy)
}

/// Memory to the DSP, 16 bits an element, as every sound NeXT's sndplay sent through the DSP
/// went: the two bytes go to the middle and low transmit bytes, the high one as the host
/// left it (0).
@Test func dmaToTheDSPFeedsTheTransmitBytes() throws {
    var rig = Rig()
    rig.board.atcFrameCounts.enabled = false
    rig.load(echo)
    rig.board.writeHostPort(0, register: 5)
    rig.ram.replaceSubrange(0x100..<0x102, with: [0x10, 0x21])
    try rig.armDMA(bytes: 2)
    rig.board.writeHostPort(0x42, register: 0)   // 16-bit DMA, TREQ: host to DSP
    try rig.run(microseconds: 100)
    let busy = rig.dma.dspReady
    #expect(!busy)
    rig.board.writeHostPort(0x00, register: 0)
    let reply = rig.receive()
    #expect(reply == [0, 0x20, 0x42])
    #expect(Array(rig.ram[0x100..<0x102]) == [0x10, 0x21])
}

/// Motorola: a change of HM1 and HM0 by itself leaves the port's DMA address counter where the
/// last element put it, so the next element still passes through the old mode's registers;
/// TREQ and RREQ together are undefined in a DMA mode, and refused.
@Test func theAddressCounterIsTheChipsAndBothDirectionsAreRefused() throws {
    var rig = Rig()
    rig.load(sender)
    try rig.armDMA(bytes: 3)
    rig.board.writeHostPort(0x21, register: 0)
    try rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x103]) == [0x12, 0x34, 0x56])
    try rig.armDMA(bytes: 3)
    rig.board.writeHostPort(0x41, register: 0)   // the 16-bit mode, without INIT
    try rig.run(microseconds: 100)
    #expect(Array(rig.ram[0x100..<0x103]) == [0xAB, 0xCD, 0xEF])

    var both = Rig()
    both.load(sender)
    try both.armDMA(bytes: 2)
    both.board.writeHostPort(0x43, register: 0)
    #expect(throws: DSPBoard.Unsupported.self) { try both.run(microseconds: 100) }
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
    stepped.load(program)
    var caught = stepped
    for (slice, word) in [(1, UInt32(0x21)), (7, 0x7FFFFF), (13, 0x123456), (64, 0x000001)] {
        try? stepped.run(microseconds: slice)
        caught.board.catchUp(microseconds: slice)
        #expect(caught.board.dsp.registerBank == stepped.board.dsp.registerBank)
        #expect(caught.board.dsp.programCounter == stepped.board.dsp.programCounter)
        #expect(caught.board.dsp.parked == stepped.board.dsp.parked)
        #expect(caught.board.isActive(dmaReady: false) == stepped.board.isActive(dmaReady: false))
        stepped.send(word)
        caught.send(word)
    }
    try? stepped.run(microseconds: 10)
    caught.board.catchUp(microseconds: 10)
    guard program == echo else { return }
    let reply = stepped.receive()
    let caughtReply = caught.receive()
    #expect(reply == caughtReply)
    #expect(reply == [0, 0, 0x42])   // the first word, $21, doubled; the rest wait for the host
}

// The DSP56001 has 512 words of program memory; its bootstrap ends when they are full, HF0
// or not, and P:$200 up is the private memory it shares with X and Y.
@Test(arguments: [false, true]) func bootstrapEndsAt512WordsWithoutHF0(turbo: Bool) throws {
    var rig = Rig(turbo: turbo)
    rig.kernelReset()
    let program = echo + [UInt32](repeating: 0, count: 512 - echo.count)
    for word in program.dropLast() { rig.send(word) }
    #expect(!rig.board.dsp.isRunning)
    rig.send(0)
    #expect(rig.board.dsp.isRunning)
    try rig.run(microseconds: 10)
    rig.send(0x000021)
    try rig.run(microseconds: 10)
    let reply = rig.receive()
    #expect(reply == [0, 0, 0x42])
}

@Test(arguments: [false, true]) func programMemoryFrom200IsSharedWithXAndY(turbo: Bool) throws {
    var rig = Rig(turbo: turbo)
    rig.load([
        0x56F400, 0x123456, // move #$123456,a
        0x567000, 0x000200, // move a,x:$200
        0x567000, 0x0011FF, // move a,x:$11ff
        0x0C0006,           // jmp $6
    ])
    try rig.run(microseconds: 20)
    for address: UInt32 in [0x200, 0x11FF] {
        for space in [DSP56K.xMemory, DSP56K.yMemory, DSP56K.pMemory] {
            #expect(word(rig.board, space, address) == 0x123456)
        }
    }
}

@Test func aFaultIsKeptUntilTheMachineResets() throws {
    var rig = Rig()
    rig.load(echo)
    try rig.run(microseconds: 10)
    #expect(rig.board.fault == nil)
    rig.load([0x000000, 0x0000FF])
    try rig.run(microseconds: 10)
    #expect(!rig.board.dsp.isRunning)
    #expect(rig.board.fault == "Unsupported instruction at P:$1, instruction $ff")
    rig.kernelReset()
    #expect(rig.board.fault != nil && rig.board.dsp.executionFault == nil)
    rig.board.reset(scr2Byte3: 0)
    #expect(rig.board.fault == nil)
}
