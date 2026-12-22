import Foundation
import GuestScreen
import i860Xp
import Testing
import NeXTdimension

// The board as its host sees it (DimensionSlot.swift; CLEANROOM_SPEC.md 3.14–3.16).

/// An EEPROM image whose reset code at $FFFFFF00 is `program`, least significant byte
/// first as the i860 fetches it in CS8 mode.
private func boardROM(_ program: [UInt32] = []) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

private let nop: UInt32 = 0xA000_0000
private let branchToSelf: UInt32 = 0x1A << 26 | 0x03FF_FFFF
/// st.c r0,dirbase: the i860 leaves the boot ROM's CS8 mode, as NeXT's kernel does first.
private let leaveCS8: UInt32 = 0x0E << 26 | 2 << 21

@Test func hostAddressesOfTheBoard() {
    // Board space is the sixteenth of the host's addresses that begins with 2; slot space
    // is the sixteen megabytes that begin with $F2.
    #expect(DimensionBoard.address(forHost: 0x2000_0000) == 0xF000_0000)
    #expect(DimensionBoard.address(forHost: 0x2800_1000) == 0xF800_1000)
    #expect(DimensionBoard.address(forHost: 0x2FFF_FFFF) == 0xFFFF_FFFF)
    #expect(DimensionBoard.address(forHost: 0xF200_0000) == 0xFF00_0000)
    #expect(DimensionBoard.address(forHost: 0xF2FF_FFE8) == 0xFFFF_FFE8)
    for other: UInt32 in [0, 0x0200_0000, 0x1FFF_FFFF, 0x3000_0000, 0x4800_0000, 0xF0FF_FFE8, 0xF1FF_FFFF, 0xF300_0000, 0xF4FF_FFF0] {
        #expect(DimensionBoard.address(forHost: other) == nil)
    }
    // The registers are the last sixteen megabytes; the slot's chip is the last 24 bytes.
    #expect(!DimensionBoard.isRegister(0xFEFF_FFFF) && DimensionBoard.isRegister(0xFF00_0000) && DimensionBoard.isRegister(0xFFFF_FFFF))
    #expect(!DimensionBoard.isSlotChip(0xFFFF_FFE7) && DimensionBoard.isSlotChip(0xFFFF_FFE8) && DimensionBoard.isSlotChip(0xFFFF_FFFF))
}

@Test func hostBytesGoToTheBoardOrToItsSlotChip() {
    var board = DimensionBoard(rom: boardROM())
    // Memory answers every byte.
    board.setHostByte(0x5A, at: 0xF800_0003)
    #expect(board.hostByte(at: 0xF800_0003) == 0x5A && board.readByte(at: 0xF800_0003) == 0x5A)
    #expect(board.hostByte(at: 0xFFFF_FFE4) == 0)
    // The chip: the ID a byte to a long word, the mask, the read-only registers.
    #expect(board.hostByte(at: 0xFFFF_FFF0) == 0xC0 && board.hostByte(at: 0xFFFF_FFFC) == 0x01)
    board.setHostByte(0x80, at: 0xFFFF_FFEC)
    #expect(board.hostByte(at: 0xFFFF_FFEC) == 0x80 && board.nbicRead(0xFFFF_FFEC) == 0x80)
    board.setHostByte(0xFF, at: 0xFFFF_FFE8)
    board.setHostByte(0, at: 0xFFFF_FFF0)
    #expect(board.hostByte(at: 0xFFFF_FFE8) == 0 && board.hostByte(at: 0xFFFF_FFF0) == 0xC0)
    // The request the slot hands to the host: the board's interrupt and the mask together.
    #expect(!board.ndIRQ)
    board.writeLong(1, at: 0xFF80_0010)
    #expect(board.ndIRQ && board.hostByte(at: 0xFFFF_FFE8) == 0x80)
    board.setHostByte(0, at: 0xFFFF_FFEC)
    #expect(!board.ndIRQ && board.hostByte(at: 0xFFFF_FFE8) == 0x80)
}

@Test func boardNeedsAMachineWithSlots() throws {
    #expect(throws: DimensionUnfit.noSlot) { _ = try Dimension.fitted(rom: boardROM(), hasSlots: false) }
    let fitted = try Dimension.fitted(rom: boardROM(), screen: .hd, hasSlots: true)
    #expect(fitted.board.screen == .hd && fitted.board.csr0 == 0)
    #expect(try Dimension.fitted(rom: boardROM(), hasSlots: true).board.screen == .standard)
}

@Test func paceTurnsHostInstructionsIntoBoardTime() throws {
    let board = Dimension(rom: boardROM([branchToSelf, nop]))
    var pace = DimensionPace()
    #expect(pace.syncedAt == 0 && !pace.isDue(at: 31) && pace.isDue(at: 32))
    // Nothing owed, nothing done.
    #expect(try pace.catchUp(board, to: 0, cyclesPerInstruction: 3, clockMHz: 25) == nil)
    #expect(board.nanosecondsToRetrace == 13_705_882)
    // 100 instructions of 3 cycles at 25 MHz are 12,000 ns.
    #expect(try pace.catchUp(board, to: 100, cyclesPerInstruction: 3, clockMHz: 25) == 0)
    #expect(pace.syncedAt == 100 && board.nanosecondsToRetrace == 13_693_882)
    #expect(!pace.isDue(at: 131) && pace.isDue(at: 132))
    // What does not divide is carried: 1 instruction at 33 MHz is 90 ns and 30/33 more,
    // so eleven of them are 1,000 ns exactly.
    var odd = DimensionPace()
    let second = Dimension(rom: boardROM([branchToSelf, nop]))
    for count in 1...11 { _ = try odd.catchUp(second, to: count, cyclesPerInstruction: 3, clockMHz: 33) }
    #expect(second.nanosecondsToRetrace == 13_704_882)
    // The host going backwards (a reset) owes nothing.
    #expect(try pace.catchUp(board, to: 50, cyclesPerInstruction: 3, clockMHz: 25) == nil && pace.syncedAt == 100)
}

@Test func instructionsPassedOverAreRestOnlyWhileTheBoardRestsToo() throws {
    let board = Dimension(rom: boardROM([branchToSelf, nop]))
    var pace = DimensionPace()
    // A working board: what the host passed over is not rest.
    pace.passedOver(400)
    #expect(try pace.catchUp(board, to: 1000, cyclesPerInstruction: 3, clockMHz: 25) == 0)
    // The loop is found idle after a few quiet runs; then the host's idle time is rest.
    var at = 1000
    while !board.idle, at < 100_000 {
        at += 1000
        _ = try pace.catchUp(board, to: at, cyclesPerInstruction: 3, clockMHz: 25)
    }
    #expect(board.idle)
    pace.passedOver(300)
    pace.passedOver(200)
    #expect(try pace.catchUp(board, to: at + 1000, cyclesPerInstruction: 3, clockMHz: 25) == 500)
    // It is counted once.
    #expect(try pace.catchUp(board, to: at + 2000, cyclesPerInstruction: 3, clockMHz: 25) == 0)
}

@Test func batchIsShortWhileTheBoardWorksAndRunsToTheRetraceWhileItIdles() throws {
    let board = Dimension(rom: boardROM([branchToSelf, nop]))
    #expect(DimensionPace.busyBatch == 512 && DimensionPace.interval == 32)
    #expect(DimensionPace.batchCap(nil, idle: true, cyclesPerInstruction: 3, clockMHz: 25) == 512)
    #expect(DimensionPace.batchCap(board, idle: false, cyclesPerInstruction: 3, clockMHz: 25) == 512)
    // 13,705,882 ns to the first blanking: x 25 MHz / 3,000 = 114,215 instructions.
    #expect(DimensionPace.batchCap(board, idle: true, cyclesPerInstruction: 3, clockMHz: 25) == 114_215)
    // Close to the retrace the short batch is the floor.
    board.advance(nanoseconds: 13_695_882)
    #expect(board.nanosecondsToRetrace == 10_000)
    #expect(DimensionPace.batchCap(board, idle: true, cyclesPerInstruction: 3, clockMHz: 25) == 512)
}

@Test func paceStopsAtAKernelThatCannotBeGivenTheScreen() throws {
    // A bigger screen, and a kernel (none) in which its description is not found.
    let board = Dimension(rom: boardROM([leaveCS8]), screen: .hd)
    var pace = DimensionPace()
    #expect(throws: DimensionUnfit.screenRefused) {
        for step in 1...20 { _ = try pace.catchUp(board, to: step * 100, cyclesPerInstruction: 3, clockMHz: 25) }
    }
    #expect(board.kernelRefusesScreen && board.cpu[.dirbase] & 0x80 == 0)
    // The refused catch-up is not counted as done.
    #expect(pace.syncedAt % 100 == 0 && pace.syncedAt < 2000)
    // NeXT's own screen is never described, so nothing is refused.
    let standard = Dimension(rom: boardROM([leaveCS8]))
    var plain = DimensionPace()
    for step in 1...20 { _ = try plain.catchUp(standard, to: step * 100, cyclesPerInstruction: 3, clockMHz: 25) }
    #expect(!standard.kernelRefusesScreen && plain.syncedAt == 2000)
}

@Test func driverPatchReachesBytesReadStraightIntoMemory() {
    // PEA 832; PEA 1120; CLR.L -(SP); MOVE.L D2,-(SP); MOVE.L A2,-(SP)
    let registration: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7, 0x2F, 0x02, 0x2F, 0x0A]
    var image = [UInt8](repeating: 0x4E, count: 64)
    image.replaceSubrange(20..<34, with: registration)
    var data = Data(image)
    DimensionBoard.describingScreen(.hd, inDriver: &data)
    image.withUnsafeMutableBytes { DimensionBoard.describingScreen(.hd, inDriver: $0) }
    #expect(Data(image) == data)
    #expect(Array(image[20..<28]) == [0x48, 0x78, 0x04, 0x38, 0x48, 0x78, 0x07, 0x80])
    // Bytes without the registration are left as they are.
    var other = [UInt8](repeating: 0x4E, count: 64)
    other.withUnsafeMutableBytes { DimensionBoard.describingScreen(.hd, inDriver: $0) }
    #expect(other == [UInt8](repeating: 0x4E, count: 64))
}
