// Clean-room NeXT magneto-optical disk controller (formatter + ECC engine without a drive),
// written from CLEANROOM_SPEC.md only.

import OpticalECC

public protocol OpticalDMA {
    /// Memory → buffer: fill `data[size...]` up to `limit`.
    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws
    /// Buffer → memory: drain from `data[limit − size]` down to size 0.
    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws
}

/// CSR2 (register 6) bits.
private struct ControlTwo: OptionSet {
    let rawValue: UInt8
    static let toggle = ControlTwo(rawValue: 0x04)
    static let clear = ControlTwo(rawValue: 0x08)
    static let blocks = ControlTwo(rawValue: 0x10)
    static let diskSized = ControlTwo(rawValue: 0x20)
    static let eccOff = ControlTwo(rawValue: 0x40)
}

/// Where the ECC engine is in a transfer.
private enum Engine {
    case done, filling, correcting, draining, waiting
}

public struct OpticalController {
    public enum Unsupported: Error, CustomStringConvertible {
        case eccBufferState, floppySelect
        public var description: String {
            switch self {
            case .eccBufferState: return "Unimplemented optical ECC buffer state"
            case .floppySelect: return "Unimplemented optical control: floppy select"
            }
        }
    }

    public static let interrupt: UInt32 = 0x0000_2000
    public static let eccStepClocks = 250
    public static let dataSize = 1024, diskSize = 1296

    public struct Buffer {
        public var data = [UInt8](repeating: 0, count: OpticalController.diskSize)
        public var size = 0
        public var limit = OpticalController.dataSize
        public init() {}
    }

    private static let eccDone: UInt8 = 0x08
    private static let dataError: UInt8 = 0x80

    private var trackHigh: UInt8 = 0
    private var trackLow: UInt8 = 0
    private var sector: UInt8 = 0
    private var sectorCountByte: UInt8 = 0
    private var sectorCount = 0
    private var status: UInt8 = 0
    private var mask: UInt8 = 0
    /// Registers $06–$16.
    private var control = [UInt8](repeating: 0, count: 17)

    private var buffers = [Buffer(), Buffer()]
    private var inputIndex = 0
    private var writing = false
    private var engine = Engine.done
    private var repeatBlock = false
    public private(set) var eccPending = false

    public init() {}

    private var csr2: ControlTwo { ControlTwo(rawValue: control[0]) }
    private var errorStatus: UInt8 {
        get { control[4] }
        set { control[4] = newValue }
    }
    private var eccCount: UInt8 {
        get { control[5] }
        set { control[5] = newValue }
    }

    // Changed in place: no copy of the buffer out and back per field.
    private var input: Buffer {
        get { buffers[inputIndex] }
        _modify { yield &buffers[inputIndex] }
    }
    private var output: Buffer {
        get { buffers[1 - inputIndex] }
        _modify { yield &buffers[1 - inputIndex] }
    }
    private mutating func swapBuffers() { inputIndex = 1 - inputIndex }

    public static func register(_ address: UInt32) -> Int? {
        guard (0x0201_2000..<0x0201_4000).contains(address) else { return nil }
        let offset = Int(address & 0x1F)
        return offset <= 0x16 ? offset : nil
    }

    public mutating func reset(interrupts: inout UInt32) {
        self = OpticalController()
        interrupts &= ~Self.interrupt
    }

    // MARK: Registers

    public func readByte(_ register: Int) -> UInt8 {
        switch register {
        case 0: return trackHigh
        case 1: return trackLow
        case 2: return sector & 0x0F
        case 3: return sectorCountByte
        case 4: return status
        case 5: return mask
        default: return control[register - 6]
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, interrupts: inout UInt32) throws {
        switch register {
        case 0: trackHigh = value
        case 1: trackLow = value
        case 2: sector = value
        case 3:
            sectorCountByte = value
            sectorCount = value == 0 ? 256 : Int(value)
        case 4:
            if value & 0x02 != 0 { throw Unsupported.floppySelect }
            status &= ~(value & 0xFC)
        case 5: mask = value
        case 6: writeCSR2(value)
        case 7: writeCSR1(value)
        case 0x0A, 0x0B: break
        default: control[register - 6] = value
        }
        updateLine(&interrupts)
    }

    private mutating func writeCSR2(_ value: UInt8) {
        control[0] = value
        let bits = ControlTwo(rawValue: value)
        if bits.contains(.toggle) { swapBuffers() }
        if bits.contains(.clear) {
            for i in buffers.indices {
                buffers[i].size = 0
                buffers[i].limit = Self.dataSize
            }
        }
        status &= ~0x03
    }

    private mutating func writeCSR1(_ value: UInt8) {
        control[1] = value
        if value == 0 {
            engine = .done
            eccPending = false
            eccCount = 0
            errorStatus = 0
        }
        if value & 0x80 != 0 { begin(writing: false) }
        if value & 0x40 != 0 { begin(writing: true) }
        if value & 0x20 != 0 { control[2] = 0; control[3] = 0 }
    }

    private mutating func updateLine(_ interrupts: inout UInt32) {
        if status & mask != 0 { interrupts |= Self.interrupt } else { interrupts &= ~Self.interrupt }
    }

    private mutating func raise(_ bit: UInt8, _ interrupts: inout UInt32) {
        status |= bit
        updateLine(&interrupts)
    }

    // MARK: Engine

    private mutating func begin(writing: Bool) {
        guard engine == .done else { return }
        self.writing = writing
        engine = writing ? .filling : .correcting
        if csr2.contains(.blocks) { repeatBlock = true }
        if writing {
            input.size = 0
            input.limit = Self.dataSize
        }
        eccPending = true
    }

    private mutating func finishSequence(_ interrupts: inout UInt32) {
        if repeatBlock {
            repeatBlock = false
            if writing {
                input.size = 0
                engine = .filling
            } else {
                engine = .correcting
            }
            eccPending = true
            return
        }
        engine = .done
        if csr2.contains(.eccOff) { raise(Self.eccDone, &interrupts) }
    }

    private mutating func decode(_ interrupts: inout UInt32) throws {
        if csr2.contains(.eccOff) && !csr2.contains(.diskSized) {
            if csr2.contains(.blocks) && repeatBlock { swapBuffers() }
            return
        }
        guard input.size == Self.diskSize else { throw Unsupported.eccBufferState }
        input.size = Self.dataSize
        input.limit = Self.dataSize
        if let corrected = ReedSolomon.decodeSector(&buffers[inputIndex].data) {
            if eccCount == 0 { eccCount = UInt8(min(corrected, 255)) }
        } else {
            errorStatus = 0x01
            raise(Self.dataError, &interrupts)
        }
        swapBuffers()
    }

    private mutating func encode() throws {
        if csr2.contains(.eccOff) && csr2.contains(.diskSized) {
            if csr2.contains(.blocks) && !repeatBlock { swapBuffers() }
            return
        }
        guard input.limit == Self.dataSize else { throw Unsupported.eccBufferState }
        input.size = Self.diskSize
        input.limit = Self.diskSize
        ReedSolomon.encodeSector(&buffers[inputIndex].data)
        swapBuffers()
    }

    public mutating func eccStep<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard eccPending else { return }
        eccPending = false
        let eccOff = csr2.contains(.eccOff)

        switch engine {
        case .done:
            return

        case .filling:
            if input.size < input.limit {
                input.limit = csr2.contains(.diskSized) ? Self.diskSize : Self.dataSize
                let before = input.size
                try dma.opticalRead(into: &buffers[inputIndex], ram: ram, interrupts: &interrupts)
                if input.size == before {
                    errorStatus = 0x08     // DMA starved
                    raise(Self.dataError, &interrupts)
                }
            }
            if input.size == input.limit { engine = .correcting }

        case .correcting where writing:
            if eccOff {
                try decode(&interrupts)
                finishSequence(&interrupts)
                return
            }
            try encode()
            engine = .waiting
            if sectorCount == 1 { raise(Self.eccDone, &interrupts) }

        case .correcting:
            if eccOff {
                if csr2.contains(.blocks) {
                    input.size = Self.dataSize
                    input.limit = Self.dataSize
                }
                try encode()
            } else {
                // Without a drive a disk sector never arrives.
                guard input.size == Self.diskSize else { eccPending = true; return }
                try decode(&interrupts)
                if sectorCount == 0 { raise(Self.eccDone, &interrupts) }
            }
            engine = .draining

        case .draining:
            let before = output.size
            try dma.opticalWrite(from: &buffers[1 - inputIndex], ram: &ram, interrupts: &interrupts)
            if output.size == before {
                finishSequence(&interrupts)
                return
            }
            if output.size == 0 {
                try dma.opticalWrite(from: &buffers[1 - inputIndex], ram: &ram, interrupts: &interrupts)
                finishSequence(&interrupts)
                return
            }

        case .waiting:
            if output.size == 0 {
                finishSequence(&interrupts)
                if sectorCount > 0 { begin(writing: true) }
                return
            }
        }
        eccPending = true
    }
}
