import Foundation
import Testing
@testable import GuestPatches

private let ramBase: UInt32 = 0x0400_0000
private let codeAt = 0x1_2340, clockAt = 0x9_8765, slotAt = 0xA_0000

/// Main memory holding the two things `BoardClock` looks for: the instructions of
/// `m68k_init` that name `cpu_clk`, and `machine_slot[0]`.
private func kernelRAM(speed: UInt8, slotSpeed: UInt8? = nil, bytes: Int = 0x10_0000) -> [UInt8] {
    var ram = [UInt8](repeating: 0x4E, count: bytes)
    let address = ramBase + UInt32(clockAt)
    // eori.w #4,d0; lea table,a0; move.b 3(a0,d0.l*4),cpu_clk.l
    let code: [UInt8] = [0x0A, 0x40, 0x00, 0x04, 0x41, 0xF9, 0x04, 0x01, 0x00, 0x00, 0x13, 0xF0, 0x0C, 0x03]
        + (0..<4).map { UInt8(truncatingIfNeeded: address >> (24 - 8 * $0)) }
    ram.replaceSubrange(codeAt..<codeAt + code.count, with: code)
    ram[clockAt] = speed
    let slot: [UInt8] = [0, 0, 0, 1, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 0, 1] + [UInt8](repeating: 0, count: 12)
        + [0, 0, 0, slotSpeed ?? speed]
    ram.replaceSubrange(slotAt..<slotAt + slot.count, with: slot)
    return ram
}

private func change(_ ram: [UInt8], board: Int, running: Int, reported: Int? = nil) -> BoardClock.Change? {
    ram.withUnsafeBytes { BoardClock.change(in: $0, ramBase: ramBase, board: board, running: running, reported: reported) }
}

@Test(arguments: [(25, 50), (33, 66)])
func boardClockChangesBothPlacesTheKernelKeepsTheSpeed(board: Int, running: Int) {
    var ram = kernelRAM(speed: UInt8(board))
    let found = change(ram, board: board, running: running)
    #expect(found == BoardClock.Change(slot: slotAt, bytes: [clockAt, slotAt + 0x1F], megahertz: UInt8(running)))
    for offset in found?.bytes ?? [] { ram[offset] = UInt8(running) }
    // Asked again with the slot it answered, there is nothing more to do.
    #expect(change(ram, board: board, running: running, reported: slotAt) == nil)
    // A reboot: the new kernel stores the board's speed again, and it is changed again.
    ram[clockAt] = UInt8(board)
    ram[slotAt + 0x1F] = UInt8(board)
    #expect(change(ram, board: board, running: running, reported: slotAt) == found)
}

@Test func boardClockWaitsUntilTheKernelHasStoredTheBoardsSpeed() {
    // No kernel in memory.
    #expect(change([UInt8](repeating: 0, count: 0x10_0000), board: 25, running: 50) == nil)
    #expect(change([], board: 25, running: 50) == nil)
    // m68k_init has not run: cpu_clk and the slot's clock are still zero.
    #expect(change(kernelRAM(speed: 0), board: 25, running: 50) == nil)
    // Only one of the two holds the board's speed.
    #expect(change(kernelRAM(speed: 25, slotSpeed: 0), board: 25, running: 50) == nil)
    #expect(change(kernelRAM(speed: 0, slotSpeed: 25), board: 25, running: 50) == nil)
    // Another board's speed is not this board's.
    #expect(change(kernelRAM(speed: 33), board: 25, running: 50) == nil)
}

@Test func boardClockNeedsTheWholeInstructionAndAClockInsideTheWindow() {
    // The move.b that follows the lea is not the one that stores cpu_clk.
    var ram = kernelRAM(speed: 25)
    ram[codeAt + 13] = 0x02
    #expect(change(ram, board: 25, running: 50) == nil)
    // cpu_clk below main memory, or beyond the first 2 MiB of it.
    for address: UInt32 in [ramBase - 1, ramBase + 0x20_0000] {
        ram = kernelRAM(speed: 25)
        for lane in 0..<4 { ram[codeAt + 14 + lane] = UInt8(truncatingIfNeeded: address >> (24 - 8 * lane)) }
        #expect(change(ram, board: 25, running: 50) == nil)
    }
    // Nothing beyond the first 2 MiB is looked at.
    var far = [UInt8](repeating: 0x4E, count: 0x30_0000)
    let near = kernelRAM(speed: 25)
    far.replaceSubrange(0x20_0000..<0x30_0000, with: near)
    #expect(change(far, board: 25, running: 50) == nil)
    #expect(BoardClock.window == 0x20_0000)
}
