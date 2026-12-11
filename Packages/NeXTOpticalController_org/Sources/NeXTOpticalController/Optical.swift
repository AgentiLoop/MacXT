import OpticalECC

/// The DMA channel that moves sectors between memory and the ECC buffers (the board's
/// optical disk channel at $50).
public protocol OpticalDMA {
    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws
    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws
}

/// Optical storage processor (OSP) registers at $02012000–$02012016 with no optical drive
/// connected, and its two-buffer ECC engine. No NeXT or Canon manual for this device is
/// held by this project, so what is modelled is only what NeXTSTEP's driver and the ROM
/// self-test ask of it. With no drive, drive commands are ignored, Read Status returns 0
/// and the formatter's disk modes never run, so only the memory-to-buffer ECC paths that
/// the ROM self-test uses can complete. Registers read zero after board reset, which is
/// this emulation's choice and not a documented reset value.
public struct OpticalController {
    public enum Unsupported: Error, CustomStringConvertible {
        case eccBufferState, floppySelect
        public var description: String {
            switch self {
            case .eccBufferState: "Unimplemented optical ECC buffer state"
            case .floppySelect: "Unimplemented optical control: floppy select"
            }
        }
    }

    // Interrupt status bit, named in NetBSD's next68k/include/cpu.h.
    public static let interrupt: UInt32 = 0x0000_2000
    // ECC steps are scheduled 250 CPU cycles apart, which is soon enough that the driver
    // never finds the engine idle when it expects it busy.
    public static let eccStepClocks = 250

    public static let dataSize = 1024, diskSize = 1296
    private static let eccDone: UInt8 = 0x08, dataError: UInt8 = 0x80
    private static let csr2Toggle: UInt8 = 0x04, csr2Clear: UInt8 = 0x08, csr2Blocks: UInt8 = 0x10
    private static let csr2Mode: UInt8 = 0x20, csr2Disabled: UInt8 = 0x40

    /// One ECC buffer: the bytes, the fill count and the transfer limit.
    public struct Buffer {
        public var data = [UInt8](repeating: 0, count: OpticalController.diskSize)
        public var size = 0
        public var limit = OpticalController.dataSize
        public init() {}
    }

    private enum Mode { case read, write }
    private enum State { case done, filling, correcting, draining, waiting }

    private var track: (high: UInt8, low: UInt8) = (0, 0)
    private var sector: UInt8 = 0
    private var sectorCountByte: UInt8 = 0
    private var sectorCount = 0
    private var status: UInt8 = 0
    private var mask: UInt8 = 0
    // Offsets $06–$16: CSR2, CSR1, drive command high/low, error status, ECC count,
    // init, format, mark, $0F and flags 0–6. Error status and ECC count are read-only.
    private var control = [UInt8](repeating: 0, count: 0x11)
    private var buffers = [Buffer(), Buffer()]
    private var input = 0, output = 1
    private var mode = Mode.read
    private var state = State.done
    private var repeatBlock = false
    public private(set) var eccPending = false

    public init() {}

    /// The canonical register offset for an address in the block, which repeats every $20
    /// bytes through $02013FFF.
    public static func register(_ address: UInt32) -> Int? {
        guard (0x0201_2000..<0x0201_4000).contains(address), address & 0x1F <= 0x16 else { return nil }
        return Int(address & 0x1F)
    }

    private var csr2: UInt8 { control[0] }
    private var errorStatus: UInt8 { get { control[4] } set { control[4] = newValue } }
    private var eccCount: UInt8 { get { control[5] } set { control[5] = newValue } }

    public mutating func reset(interrupts: inout UInt32) {
        self = OpticalController()
        interrupts &= ~Self.interrupt
    }

    public func readByte(_ register: Int) -> UInt8 {
        switch register {
        case 0: track.high
        case 1: track.low
        case 2: sector & 0x0F // the increment nibble is write-only
        case 3: sectorCountByte
        case 4: status
        case 5: mask
        default: control[register - 6]
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, interrupts: inout UInt32) throws {
        switch register {
        case 0: track.high = value
        case 1: track.low = value
        case 2: sector = value
        case 3:
            sectorCountByte = value
            sectorCount = value == 0 ? 256 : Int(value)
        case 4:
            // GPO selects the floppy on the 68030 Computer, which is not modeled. RESET
            // (bit 0) starts or stops drives, and none are connected.
            if value & 2 != 0 { throw Unsupported.floppySelect }
            status &= ~(value & 0xFC)
        case 5: mask = value
        case 6:
            control[0] = value
            if value & Self.csr2Toggle != 0 { swap(&input, &output) }
            if value & Self.csr2Clear != 0 {
                for index in buffers.indices { buffers[index].size = 0; buffers[index].limit = Self.dataSize }
            }
            // Selecting either drive connects nothing: no completion or attention signal.
            status &= ~0x03
        case 7:
            control[1] = value
            if value == 0 { // formatter reset
                state = .done
                eccPending = false
                eccCount = 0
                errorStatus = 0
            }
            if value & 0x80 != 0 { startRead() }
            if value & 0x40 != 0 { startWrite() }
            if value & 0x20 != 0 { control[2] = 0; control[3] = 0 } // Read Status: no drive
        case 0x0A, 0x0B: break
        default: control[register - 6] = value
        }
        updateInterrupt(&interrupts)
    }

    private func updateInterrupt(_ interrupts: inout UInt32) {
        if status & mask != 0 { interrupts |= Self.interrupt } else { interrupts &= ~Self.interrupt }
    }

    private mutating func raise(_ bit: UInt8, _ interrupts: inout UInt32) {
        status |= bit
        updateInterrupt(&interrupts)
    }

    // The ECC engine's two directions. No NeXT or Canon manual for the OSP is held by
    // this project, so each models only what the ROM self-test and NeXTSTEP's driver ask.
    private mutating func startWrite() {
        guard state == .done else { return }
        mode = .write
        state = .filling
        if csr2 & Self.csr2Blocks != 0 { repeatBlock = true }
        buffers[input].size = 0
        buffers[input].limit = Self.dataSize
        eccPending = true
    }

    private mutating func startRead() {
        guard state == .done else { return }
        mode = .read
        state = .correcting
        if csr2 & Self.csr2Blocks != 0 { repeatBlock = true }
        eccPending = true
    }

    private mutating func sequenceDone(_ interrupts: inout UInt32) {
        if repeatBlock {
            repeatBlock = false
            if mode == .write {
                buffers[input].size = 0
                state = .filling
            } else {
                state = .correcting
            }
            eccPending = true
            return
        }
        state = .done
        if csr2 & Self.csr2Disabled != 0 { raise(Self.eccDone, &interrupts) }
    }

    private mutating func decode(_ interrupts: inout UInt32) throws {
        if csr2 & Self.csr2Disabled != 0 && csr2 & Self.csr2Mode == 0 {
            if csr2 & Self.csr2Blocks != 0 && repeatBlock { swap(&input, &output) }
        } else if buffers[input].size == Self.diskSize {
            buffers[input].size = Self.dataSize
            buffers[input].limit = Self.dataSize
            if let corrected = ReedSolomon.decodeSector(&buffers[input].data) {
                if eccCount == 0 { eccCount = UInt8(clamping: corrected) }
            } else {
                errorStatus = 0x01
                raise(Self.dataError, &interrupts)
            }
            swap(&input, &output)
        } else {
            throw Unsupported.eccBufferState // No documented behaviour for this state.
        }
    }

    private mutating func encode() throws {
        if csr2 & Self.csr2Disabled != 0 && csr2 & Self.csr2Mode != 0 {
            if csr2 & Self.csr2Blocks != 0 && !repeatBlock { swap(&input, &output) }
        } else if buffers[input].limit == Self.dataSize {
            buffers[input].size = Self.diskSize
            buffers[input].limit = Self.diskSize
            ReedSolomon.encodeSector(&buffers[input].data)
            swap(&input, &output)
        } else {
            throw Unsupported.eccBufferState // No documented behaviour for this state.
        }
    }

    /// One ECC step. `eccPending` stays set while more steps follow.
    public mutating func eccStep<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard eccPending else { return }
        eccPending = false
        switch state {
        case .done:
            return
        case .filling:
            if buffers[input].size < buffers[input].limit {
                buffers[input].limit = csr2 & Self.csr2Mode != 0 ? Self.diskSize : Self.dataSize
                let before = buffers[input].size
                try dma.opticalRead(into: &buffers[input], ram: ram, interrupts: &interrupts)
                if buffers[input].size == before {
                    errorStatus = 0x08 // DMA starved
                    raise(Self.dataError, &interrupts)
                }
            }
            if buffers[input].size == buffers[input].limit { state = .correcting }
        case .correcting:
            if mode == .write {
                if csr2 & Self.csr2Disabled != 0 {
                    try decode(&interrupts)
                    sequenceDone(&interrupts)
                    return
                }
                try encode() // then wait for a disk write, which never comes without a drive
                state = .waiting
                if sectorCount == 1 { raise(Self.eccDone, &interrupts) }
            } else {
                if csr2 & Self.csr2Disabled != 0 {
                    if csr2 & Self.csr2Blocks != 0 {
                        buffers[input].size = Self.dataSize
                        buffers[input].limit = Self.dataSize
                    }
                    try encode()
                } else {
                    // A sector from the disk: none arrives without a drive.
                    guard buffers[input].size == Self.diskSize else { break }
                    try decode(&interrupts)
                    if sectorCount == 0 { raise(Self.eccDone, &interrupts) }
                }
                state = .draining
            }
        case .draining:
            let before = buffers[output].size
            try dma.opticalWrite(from: &buffers[output], ram: &ram, interrupts: &interrupts)
            if buffers[output].size == before {
                sequenceDone(&interrupts)
                return
            }
            if buffers[output].size == 0 {
                try dma.opticalWrite(from: &buffers[output], ram: &ram, interrupts: &interrupts)
                sequenceDone(&interrupts)
                return
            }
        case .waiting:
            if buffers[output].size == 0 {
                sequenceDone(&interrupts)
                if sectorCount > 0 { startWrite() }
                return
            }
        }
        eccPending = true
    }
}
