// The board as its host sees it: where it answers in the host's address space, which of the
// host's accesses its slot's interface chip takes, how far the i860 runs for the host's
// instructions, and what the board cannot be fitted to. From CLEANROOM_SPEC.md, sections
// 3.14–3.16 (host addresses, pace, unfit).
// Manual: for the slot's two address ranges and the interface chip's registers in the last
//   bytes of the slot space, NeXT's NextBus Interface Chip Specification (1990), chapters 1
//   and 4, and the NeXTbus chapter of NeXT's "Writing Loadable Kernel Servers". The i860's
//   side of the pace is the Intel
//   i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C (one cycle per
//   instruction or aligned pair); keeping the two processors in proportion, and the batch
//   sizes, are MacXT's own.
import Foundation
import GuestScreen

// MARK: - The host's addresses

public extension DimensionBoard {
    /// The board's own address for a host address in its board space ($2xxxxxxx) or its slot
    /// space ($F2xxxxxx); nil for every other host address.
    @inlinable static func address(forHost address: UInt32) -> UInt32? {
        if address >> 28 == 0x2 { return address | 0xF000_0000 }
        if address >> 24 == 0xF2 { return address | 0x0F00_0000 }
        return nil
    }

    /// A board address among the registers: the host ends its batch after touching one, so
    /// the i860 sees it on time.
    @inlinable static func isRegister(_ address: UInt32) -> Bool { address >= 0xFF00_0000 }

    /// A board address in the slot's interface chip: the last 24 bytes, from the Interrupt
    /// register at $FsFFFFE8 to the end of the ID register, a byte wide to the host.
    @inlinable static func isSlotChip(_ address: UInt32) -> Bool { address >= 0xFFFF_FFE8 }

    /// The host reads a byte at a board address.
    @inlinable mutating func hostByte(at address: UInt32) -> UInt8 {
        Self.isSlotChip(address) ? nbicRead(address) : readByte(at: address)
    }

    /// The host writes a byte at a board address.
    @inlinable mutating func setHostByte(_ value: UInt8, at address: UInt32) {
        if Self.isSlotChip(address) { nbicWrite(value, address) } else { writeByte(value, at: address) }
    }
}

// MARK: - What the board cannot be fitted to

/// Why a NeXTdimension cannot be part of a machine.
public enum DimensionUnfit: Error, Equatable, Sendable {
    /// The machine has no NextBus slot to put it in.
    case noSlot
    /// The board's kernel is not one whose screen description is known, so another screen
    /// size cannot be given to it (CLEANROOM_II.md 4.10).
    case screenRefused
}

public extension Dimension {
    /// The board for slot 2 of a machine, which must have NextBus slots.
    static func fitted(rom: Data, screen: ScreenSize = .standard, hasSlots: Bool) throws -> Dimension {
        guard hasSlots else { throw DimensionUnfit.noSlot }
        return Dimension(rom: rom, screen: screen)
    }
}

// MARK: - The i860 in step with the host

/// Keeps the board's time in proportion to the host processor's instructions.
public struct DimensionPace: Sendable {
    /// Host instructions between two catch-ups while the host runs one instruction at a time.
    @inlinable public static var interval: Int { 32 }
    /// The most host instructions in one batch while the i860 works.
    @inlinable public static var busyBatch: Int { 512 }

    /// The host's instruction count at the last catch-up.
    public private(set) var syncedAt = 0
    private var nanoCarry = 0
    private var skipped = 0

    public init() {}

    /// Whether the host has run far enough since the last catch-up to owe another.
    @inlinable public func isDue(at instructions: Int) -> Bool { instructions - syncedAt >= Self.interval }

    /// The host passed over `count` instructions of an idle loop without executing them.
    public mutating func passedOver(_ count: Int) { skipped += count }

    /// Runs the board up to the host's instruction count: each host instruction is
    /// `cyclesPerInstruction` cycles of a `clockMHz` clock, and the nanoseconds that do not
    /// divide are carried to the next call. Answers nil when the host has not moved; else the
    /// host instructions passed over since the last catch-up during which the board did no
    /// work either (the host may count them as rest), 0 if the board worked.
    public mutating func catchUp(_ board: Dimension, to instructions: Int,
                                 cyclesPerInstruction: Int, clockMHz: Int) throws -> Int? {
        let behind = instructions - syncedAt
        guard behind > 0 else { return nil }
        let scaled = behind * cyclesPerInstruction * 1000 + nanoCarry
        nanoCarry = scaled % clockMHz
        let work = board.advance(nanoseconds: scaled / clockMHz)
        if board.kernelRefusesScreen { throw DimensionUnfit.screenRefused }
        syncedAt = instructions
        let rest = work == 0 ? skipped : 0
        skipped = 0
        return rest
    }

    /// The most host instructions to run before the board is caught up again: `busyBatch`
    /// while the i860 works; while it idles, as many as fit before its next retrace, if more.
    @inlinable public static func batchCap(_ board: Dimension?, idle: Bool,
                                           cyclesPerInstruction: Int, clockMHz: Int) -> Int {
        guard idle, let board else { return busyBatch }
        return Swift.max(busyBatch, board.nanosecondsToRetrace * clockMHz / (cyclesPerInstruction * 1000))
    }
}
