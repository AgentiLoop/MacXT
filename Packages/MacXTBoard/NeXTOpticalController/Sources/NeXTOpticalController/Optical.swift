// Manual: none held: no NeXT or Canon manual for the optical storage processor is held by the
//   project; behaviour is in this package's CLEANROOM_SPEC.md.

import OpticalECC

public protocol OpticalDMA {
    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws
    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws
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
    public private(set) var eccPending = false
    private enum Phase { case idle, loading, coding, unloading, parked }
    private var phase = Phase.idle
    private var registers = [UInt8](repeating: 0, count: 23)
    private var sectors = 0
    private var writing = false
    private var another = false
    private var intake = Buffer()
    private var outlet = Buffer()
    private var bypass: Bool { registers[6] & 0x40 != 0 }
    private var diskSized: Bool { registers[6] & 0x20 != 0 }
    private var doubleSector: Bool { registers[6] & 0x10 != 0 }

    public init() {}
    public static func register(_ address: UInt32) -> Int? {
        guard (0x0201_2000..<0x0201_4000).contains(address), address & 31 <= 22 else { return nil }
        return Int(address & 31)
    }
    public mutating func reset(interrupts: inout UInt32) {
        self = Self()
        interrupts &= ~Self.interrupt
    }
    public func readByte(_ register: Int) -> UInt8 {
        precondition((0...22).contains(register))
        return registers[register] & (register == 2 ? 0x0F : 0xFF)
    }
    private mutating func refresh(_ interrupts: inout UInt32) {
        interrupts = (interrupts & ~Self.interrupt) | (registers[4] & registers[5] == 0 ? 0 : Self.interrupt)
    }
    private mutating func report(_ bits: UInt8, _ interrupts: inout UInt32) {
        registers[4] |= bits
        refresh(&interrupts)
    }
    private mutating func exchange() { swap(&intake, &outlet) }
    private mutating func start(writing: Bool) {
        guard phase == .idle else { return }
        self.writing = writing
        if doubleSector { another = true }
        if writing {
            intake.size = 0
            intake.limit = Self.dataSize
            phase = .loading
        } else { phase = .coding }
        eccPending = true
    }
    public mutating func writeByte(_ value: UInt8, register: Int, interrupts: inout UInt32) throws {
        precondition((0...22).contains(register))
        switch register {
        case 4:
            guard value & 2 == 0 else { throw Unsupported.floppySelect }
            registers[4] &= ~(value & 0xFC)
        case 10, 11: break
        default:
            registers[register] = value
            switch register {
            case 3: sectors = value == 0 ? 256 : Int(value)
            case 6:
                if value & 4 != 0 { exchange() }
                if value & 8 != 0 {
                    intake.size = 0
                    outlet.size = 0
                    intake.limit = Self.dataSize
                    outlet.limit = Self.dataSize
                }
            case 7:
                if value == 0 {
                    phase = .idle
                    eccPending = false
                    registers[10] = 0
                    registers[11] = 0
                }
                if value & 0x80 != 0 { start(writing: false) }
                if value & 0x40 != 0 { start(writing: true) }
                if value & 0x20 != 0 {
                    registers[8] = 0
                    registers[9] = 0
                }
            default: break
            }
        }
        refresh(&interrupts)
    }
    private mutating func encode() throws {
        if bypass && diskSized {
            if doubleSector && !another { exchange() }
            return
        }
        guard intake.limit == Self.dataSize else { throw Unsupported.eccBufferState }
        intake.size = Self.diskSize
        intake.limit = Self.diskSize
        ReedSolomon.encodeSector(&intake.data)
        exchange()
    }
    private mutating func check(_ interrupts: inout UInt32) throws {
        if bypass && !diskSized {
            if doubleSector && another { exchange() }
            return
        }
        guard intake.size == Self.diskSize else { throw Unsupported.eccBufferState }
        intake.size = Self.dataSize
        intake.limit = Self.dataSize
        if let corrections = ReedSolomon.decodeSector(&intake.data) {
            if registers[11] == 0 { registers[11] = UInt8(min(corrections, 255)) }
        } else {
            registers[10] = 1
            report(0x80, &interrupts)
        }
        exchange()
    }
    private mutating func finish(_ interrupts: inout UInt32) {
        if another {
            another = false
            if writing {
                intake.size = 0
                phase = .loading
            } else { phase = .coding }
            eccPending = true
        } else {
            phase = .idle
            eccPending = false
            if bypass { report(8, &interrupts) }
        }
    }
    public mutating func eccStep<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard eccPending else { return }
        eccPending = false
        switch phase {
        case .idle: break
        case .loading:
            if intake.size < intake.limit {
                intake.limit = diskSized ? Self.diskSize : Self.dataSize
                let before = intake.size
                try dma.opticalRead(into: &intake, ram: ram, interrupts: &interrupts)
                if intake.size == before {
                    registers[10] = 8
                    report(0x80, &interrupts)
                }
            }
            if intake.size == intake.limit { phase = .coding }
            eccPending = true
        case .coding:
            if writing {
                if bypass {
                    try check(&interrupts)
                    finish(&interrupts)
                } else {
                    try encode()
                    phase = .parked
                    if sectors == 1 { report(8, &interrupts) }
                    eccPending = true
                }
            } else {
                if bypass {
                    if doubleSector { intake.size = Self.dataSize; intake.limit = Self.dataSize }
                    try encode()
                    phase = .unloading
                } else if intake.size == Self.diskSize {
                    try check(&interrupts)
                    if sectors == 0 { report(8, &interrupts) }
                    phase = .unloading
                }
                eccPending = true
            }
        case .unloading:
            let before = outlet.size
            try dma.opticalWrite(from: &outlet, ram: &ram, interrupts: &interrupts)
            if outlet.size == before { finish(&interrupts) }
            if outlet.size == 0 {
                try dma.opticalWrite(from: &outlet, ram: &ram, interrupts: &interrupts)
                finish(&interrupts)
            } else if outlet.size != before { eccPending = true }
        case .parked:
            if outlet.size == 0 {
                finish(&interrupts)
                if phase == .idle && sectors > 0 { start(writing: true) }
            } else { eccPending = true }
        }
    }
}
