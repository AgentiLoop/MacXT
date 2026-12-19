// Manual: none held: no NeXT or Canon manual for the optical storage processor is held by the
//   project. What is here is what the NeXTcube's ROM asks of the chip in its power-on test
//   (NeXT's "System Test Error Codes", MO Drive ECC Tests, codes 81-86) and what the ROMs and
//   the kernels write to it with no drive attached. The measurements are in this package's
//   CLEANROOM_SPEC.md, "Evidence".

import OpticalECC

/// The optical channel of the DMA controller, as the chip's block store uses it.
public protocol OpticalDMA {
    /// Up to `count` bytes from main memory, in order; fewer, or none, when the channel is not
    /// enabled or has no more to give.
    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8]
    /// Puts bytes into main memory, in order, and answers how many the channel took.
    mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int
}

/// The optical storage processor of a NeXT CPU board with no drive attached: 23 byte registers
/// and a store for one block, which it fills from memory or empties to memory through the
/// optical DMA channel, adding the block's check bytes on the way out or using them to put the
/// block right on the way in.
public struct OpticalController {
    public static let registerCount = 23
    /// Register 4: a 1 in bit 3 says the last command is done; writing a 1 to a bit clears it.
    static let status = 4, done: UInt8 = 0x08
    /// Register 6: bit 6 keeps a block between memory and the store (the only way a block can
    /// go with no drive); bit 5 says that memory's side of it is the block with its check bytes.
    static let mode = 6, storeOnly: UInt8 = 0x40, checkedInMemory: UInt8 = 0x20
    /// Register 7: bit 6 fills the store from memory, bit 7 empties it to memory.
    static let command = 7, fill: UInt8 = 0x40, empty: UInt8 = 0x80
    /// Register 11: how many bytes the last block put right had wrong.
    static let corrected = 11

    private enum Work { case none, filling, emptying }

    private var registers = [UInt8](repeating: 0, count: registerCount)
    /// The block in the store, without check bytes.
    private var block = [UInt8](repeating: 0, count: ReedSolomon.plainBytes)
    /// The bytes on their way: gathered so far when filling, all to go out when emptying.
    private var passing: [UInt8] = []
    private var wanted = 0
    private var stored = 0
    private var work = Work.none
    /// A command is waiting and something it waits for may have changed.
    public private(set) var wantsService = false

    public init() {}

    /// The register an address names: 0 to 22 at $02012000.
    public static func register(_ address: UInt32) -> Int? {
        let offset = address &- 0x0201_2000
        return offset < UInt32(registerCount) ? Int(offset) : nil
    }

    public mutating func reset() { self = Self() }

    public func readByte(_ register: Int) -> UInt8 { registers[register] }

    public mutating func writeByte(_ value: UInt8, register: Int) {
        switch register {
        case Self.status: registers[Self.status] &= ~value
        case Self.command:
            registers[Self.command] = value
            begin(value)
        default: registers[register] = value
        }
    }

    private mutating func begin(_ command: UInt8) {
        let checked = registers[Self.mode] & Self.checkedInMemory != 0
        work = .none
        if registers[Self.mode] & Self.storeOnly != 0 {
            if command & Self.fill != 0 {
                work = .filling
                passing = []
                wanted = checked ? ReedSolomon.checkedBytes : ReedSolomon.plainBytes
            } else if command & Self.empty != 0 {
                work = .emptying
                passing = checked ? block : ReedSolomon.checked(block)
                stored = 0
            }
        }
        wantsService = work != .none
    }

    /// Told that a register of the optical DMA channel was written.
    public mutating func channelChanged() {
        if work != .none { wantsService = true }
    }

    /// Moves what the channel allows of the waiting command's block. With the whole block
    /// moved the command is done.
    public mutating func service<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) {
        wantsService = false
        switch work {
        case .none: return
        case .filling:
            passing += dma.opticalBytes(wanted - passing.count, ram: ram, interrupts: &interrupts)
            guard passing.count == wanted else { return }
            if wanted == ReedSolomon.checkedBytes {
                let result = ReedSolomon.plain(fromChecked: passing)
                block = result.block
                registers[Self.corrected] = UInt8(min(result.corrected, 255))
            } else {
                block = passing
            }
        case .emptying:
            stored += dma.opticalStore(passing[stored...], ram: &ram, interrupts: &interrupts)
            guard stored == passing.count else { return }
        }
        work = .none
        passing = []
        registers[Self.status] |= Self.done
    }
}
