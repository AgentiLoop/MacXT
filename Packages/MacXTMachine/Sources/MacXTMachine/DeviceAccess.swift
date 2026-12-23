// The processor among the devices: the board's own, the NextBus interface chip, the PV disk and
// a NeXTdimension in its slot; and when device time has to be brought up to it. From
// CLEANROOM_SPEC.md 3.2.3 to 3.2.5.
// Manual: NetBSD sys/arch/next68k/include/cpu.h (device register addresses); NeXT's NextBus
//   Interface Chip Specification (1990) for the slot. The rest is what NeXT's ROMs and systems
//   were measured to need.

import M68K
import NeXTInterfaceChip
import NeXTdimension
import PVBlock

// MARK: - Device time and the devices

extension NeXTBus {
    /// Any access to something other than ROM, RAM and video memory begins here. Inside a
    /// batch, device time is first brought up to the instruction making the access, which
    /// is then the batch's last: the access sees exactly what it would one step at a time.
    @inline(__always) private mutating func enterDeviceSpace() throws {
        if !deviceTimeExact { try bringDeviceTimeForward() }
        timing.disturb()
        needsAttention = true
    }

    /// The event counter's four bytes ($0201A000, also in the mirror): the kernel's
    /// microsecond clock, which its delay loops poll millions of times in a boot.
    static let eventCounterBase: UInt32 = 0x0201_A000
    /// Device time in microseconds, and the event counter as its first byte last latched it.
    var deviceMicroseconds: UInt64 { board.microseconds }
    var eventCounterLatch: UInt32 { board.eventLatch }
    static let interruptStatusBase: UInt32 = 0x0200_7000
    static let interruptMaskBase: UInt32 = 0x0200_7800
    /// The keyboard/mouse/sound chip's sound, input and line status bytes: its data word at
    /// $0200E008–B is not here, since taking it acknowledges the interrupt.
    static let keyboardMouseStatusBase: UInt32 = 0x0200_E000
    static let bmapChipBase: UInt32 = 0x020C_0000
    /// System control register 2: stored bytes (the clock chip's serial data line in byte 2
    /// is stored when written).
    static let systemControl2Base: UInt32 = 0x0200_D000
    /// The optical disk controller's 23 registers, each a stored byte its reading leaves alone.
    static let opticalControllerBase: UInt32 = 0x0201_2000
    /// The hardclock timer's two count bytes: its control byte at $02016004 is not here, since
    /// reading it takes back the timer's interrupt.
    static let hardclockCountBase: UInt32 = 0x0201_6000

    /// Device registers whose reading changes nothing in any device but, for the event
    /// counter, its own latch, which only its own bytes read: the event counter, the interrupt
    /// status and mask, the keyboard/mouse/sound chip's three status bytes, system control
    /// register 2, the optical controller, the hardclock's count, and on the non-turbo boards
    /// the BMAP chip (stored bytes; byte $34 also reflects whether a network is attached,
    /// which changes only between batches). Measured as the most read device registers of a
    /// NeXTSTEP 3.3 boot: the ROM and kernel poll each in a loop.
    @inline(__always) private mutating func readsWithoutSideEffects(_ device: UInt32) -> Bool {
        device &- Self.eventCounterBase < 4
            || device &- Self.interruptStatusBase < 4
            || device &- Self.interruptMaskBase < 4
            || device &- Self.keyboardMouseStatusBase < 3
            || device &- Self.systemControl2Base < 4
            || device &- Self.opticalControllerBase < 23
            || device &- Self.hardclockCountBase < 2
            || (!turbo && (device & 0x7FFF_FFFF) &- Self.bmapChipBase < 0x40)
    }

    /// `width` bytes of such registers, read without ending the CPU's batch. What they answer is a
    /// function of the devices' state, and the devices change only with device time or with a
    /// device access that does change something (which still ends the batch). So once device
    /// time is brought up to the reading instruction the answer is the one a step-by-step run
    /// gives, and nothing a later instruction of the batch sees has changed: the batch was
    /// planned short of every device deadline. Device time stays marked behind, so a later
    /// device access in the batch catches up from here.
    @inline(never) private mutating func readSideEffectFreeDevice(at device: UInt32, width: UInt32) throws -> UInt32 {
        if !deviceTimeExact {
            try advance(instructions: batchDone - batchCaughtUp)
            batchCaughtUp = batchDone
        }
        sideEffectFreeDeviceReads &+= Int(width)
        var value: UInt32 = 0
        for address in device..<device + width {
            let lane = address &- Self.eventCounterBase
            let byte = lane < 4 ? board.eventCounterByte(Int(lane)) : try board.readByteIfMapped(at: address) ?? 0
            value = value << 8 | UInt32(byte)
        }
        return value
    }
}

// MARK: - The board's devices

extension NeXTBus {
    /// `width` bytes among the board's devices as one access; nil if they have to be read in
    /// halves. A single byte is always answered, or nobody is there.
    mutating func readDevice(_ address: UInt32, _ width: Int) throws -> UInt32? {
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        // No two groups of such registers touch, so the first and the last byte speak for those
        // between. Device time is brought up once, not for every byte.
        if readsWithoutSideEffects(device), width == 1 || readsWithoutSideEffects(device &+ UInt32(width - 1)) {
            return try readSideEffectFreeDevice(at: device, width: UInt32(width))
        }
        if width == 1 { return UInt32(try readDeviceByte(device, at: address)) }
        guard width == 4, board.readDMALong(at: device) != nil else { return nil }
        try enterDeviceSpace()
        return board.readDMALong(at: device)
    }

    /// Answers whether the access was made; if not it has to be made in halves.
    mutating func writeDevice(_ value: UInt32, _ address: UInt32, _ width: Int) throws -> Bool {
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        switch width {
        case 1:
            try writeDeviceByte(UInt8(truncatingIfNeeded: value), device, at: address)
            return true
        case 4: return try writeDeviceLong(value, device)
        default: return false
        }
    }

    private mutating func readDeviceByte(_ device: UInt32, at address: UInt32) throws -> UInt8 {
        try enterDeviceSpace()
        if let byte = try board.readByteIfMapped(at: device) { return byte }
        switch try outsideTheBoard(device, at: address, write: false) {
        case .boardRegister(let register):
            guard let byte = chip.boardByte(register) else { throw NeXTBusError(address: address, write: false) }
            return byte
        case .slotRegister(let register): return chip.slotByte(register)
        case .undecoded: return 0
        }
    }

    private mutating func writeDeviceByte(_ value: UInt8, _ device: UInt32, at address: UInt32) throws {
        try enterDeviceSpace()
        if try board.writeByteIfMapped(value, at: device) { return }
        switch try outsideTheBoard(device, at: address, write: true) {
        case .boardRegister(let register): chip.setBoardByte(value, register)
        case .slotRegister(let register): chip.setSlotByte(value, register)
        case .undecoded: break
        }
    }

    /// The registers that take a long whole: DMA, the turbo ADB, and the data ports of the
    /// keyboard/mouse/sound chip and the printer. Answers whether one of them took it.
    private mutating func writeDeviceLong(_ value: UInt32, _ device: UInt32) throws -> Bool {
        if (0x0200_0000...0x022F_FFFF).contains(device) { try enterDeviceSpace() }
        if try board.writeDMALong(value, at: device) { return true }
        if try board.writeADBLong(value, at: device) { return true }
        switch device {
        case 0x0200_E004: try board.writeKMSData(value)
        case 0x0200_F004: try board.writePrinterData(value)
        default: return false
        }
        return true
    }

    /// What a device address is that no register of the board's has.
    private enum OutsideTheBoard {
        /// The interface chip, by its register on the board's own bus or on the NextBus.
        case boardRegister(UInt32), slotRegister(UInt32)
        /// The window 68040 boards leave undecoded.
        case undecoded
    }

    /// Throws where nobody answers: a bus error in space the board knows to be empty, the end
    /// of the run at an address MacXT does not know.
    private mutating func outsideTheBoard(_ device: UInt32, at address: UInt32, write: Bool) throws -> OutsideTheBoard {
        let nobody = NeXTBusError(address: address, write: write)
        if BusMemory.absent(device, slots: hasSlots, chipInBoardSpace: chipInBoardSpace) { throw nobody }
        if let register = InterfaceChip.boardRegister(device) { return .boardRegister(register) }
        if InterfaceChip.isNextBus(device) {
            guard let register = InterfaceChip.slotRegister(device) else { throw nobody }
            return .slotRegister(register)
        }
        if BusMemory.undecodedDeviceWindow(device, mirrorsDeviceSpace: foldsMirror) { return .undecoded }
        throw MachineError.unmapped(address, write: write)
    }
}

// MARK: - The PV disk

extension NeXTBus {
    /// A byte of one of its registers, each a long, most significant byte first.
    mutating func readPVDisk(_ disk: PVBlockDevice, _ offset: UInt32) throws -> UInt32 {
        try enterDeviceSpace()
        return disk.readRegister(offset & ~3) >> ((3 - offset & 3) * 8) & 0xFF
    }

    mutating func writePVDisk(_ disk: PVBlockDevice, _ value: UInt32, _ offset: UInt32) throws {
        try enterDeviceSpace()
        // Through `ramBytes`, not `ram`: a read into memory marks the pages it filled rather
        // than advancing the RAM epoch, which every compiled block and the kernel patches'
        // search would then have to answer with a full pass over memory.
        let banks = ramBanks
        let mapping: ((UInt32) -> Int?)? = banks.isFull ? nil : { banks.index(offset: Int($0 &- Self.ramBase)) }
        disk.writeRegister(value, at: offset, ram: &ramBytes, ramBase: Self.ramBase, ramIndex: mapping)
        guard offset == 36, value == 1, disk.completed > 0 else { return }
        var done: UInt32 = 0
        while done < disk.completed {
            let address = disk.address + done
            let count = min(disk.completed - done, 0x1000 - (address & 0xFFF))
            if let index = ramIndex(of: address, width: count) { ramPages.wrote(from: index, count: Int(count)) }
            done += count
        }
        memoryWrites &+= 1
    }
}

// MARK: - A NeXTdimension in its slot

extension NeXTBus {
    /// `slot` is the board's own address. Nil: the slot's interface chip, which is a byte wide.
    mutating func readSlot(_ board: Dimension, _ slot: UInt32, _ width: Int) -> UInt32? {
        if DimensionBoard.isRegister(slot) { needsAttention = true }
        if width == 1 { return UInt32(board.board.hostByte(at: slot)) }
        if DimensionBoard.isSlotChip(slot) { return nil }
        return width == 2 ? UInt32(board.board.readWord(at: slot)) : board.board.longRead(at: slot)
    }

    /// Answers whether the access was made; if not it has to be made in halves.
    mutating func writeSlot(_ board: Dimension, _ value: UInt32, _ slot: UInt32, _ width: Int) -> Bool {
        if DimensionBoard.isRegister(slot) { needsAttention = true }
        if width > 1, DimensionBoard.isSlotChip(slot) { return false }
        if dimensionIdle {
            // An idling i860 must hear of the write on time: it ends the batch.
            board.hostWillWrite()
            needsAttention = true
            dimensionIdle = false
        }
        switch width {
        case 1: board.board.setHostByte(UInt8(truncatingIfNeeded: value), at: slot)
        case 2: board.board.writeWord(UInt16(truncatingIfNeeded: value), at: slot)
        default: board.board.writeLong(value, at: slot)
        }
        memoryWrites &+= 1
        return true
    }
}
