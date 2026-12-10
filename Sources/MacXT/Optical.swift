/// Optical storage processor (OSP) registers at $02012000–$02012016 with no optical drive
/// connected, and its two-buffer ECC engine. No NeXT or Canon manual for this device is
/// held by this project, so what is modelled is only what NeXTSTEP's driver and the ROM
/// self-test ask of it. With no drive, drive commands are ignored, Read Status returns 0
/// and the formatter's disk modes never run, so only the memory-to-buffer ECC paths that
/// the ROM self-test uses can complete. Registers read zero after board reset, which is
/// this emulation's choice and not a documented reset value.
struct OpticalController {
    enum Unsupported: Error, CustomStringConvertible {
        case eccBufferState
        var description: String { "Unimplemented optical ECC buffer state" }
    }

    // Interrupt status bit, named in NetBSD's next68k/include/cpu.h.
    static let interrupt: UInt32 = 0x0000_2000
    // ECC steps are scheduled 250 CPU cycles apart, which is soon enough that the driver
    // never finds the engine idle when it expects it busy.
    static let eccStepClocks = 250

    static let dataSize = 1024, diskSize = 1296
    private static let eccDone: UInt8 = 0x08, dataError: UInt8 = 0x80
    private static let csr2Toggle: UInt8 = 0x04, csr2Clear: UInt8 = 0x08, csr2Blocks: UInt8 = 0x10
    private static let csr2Mode: UInt8 = 0x20, csr2Disabled: UInt8 = 0x40

    /// One ECC buffer: the bytes, the fill count and the transfer limit.
    struct Buffer {
        var data = [UInt8](repeating: 0, count: OpticalController.diskSize)
        var size = 0
        var limit = OpticalController.dataSize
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
    private(set) var eccPending = false

    /// The canonical register offset for an address in the block, which repeats every $20
    /// bytes through $02013FFF.
    static func register(_ address: UInt32) -> Int? {
        guard (0x0201_2000..<0x0201_4000).contains(address), address & 0x1F <= 0x16 else { return nil }
        return Int(address & 0x1F)
    }

    private var csr2: UInt8 { control[0] }
    private var errorStatus: UInt8 { get { control[4] } set { control[4] = newValue } }
    private var eccCount: UInt8 { get { control[5] } set { control[5] = newValue } }

    mutating func reset(interrupts: inout UInt32) {
        self = OpticalController()
        interrupts &= ~Self.interrupt
    }

    func readByte(_ register: Int) -> UInt8 {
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

    mutating func writeByte(_ value: UInt8, register: Int, interrupts: inout UInt32) throws {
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
            if value & 2 != 0 { throw BoardRegisters.UnsupportedControl.opticalFloppySelect }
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
    mutating func eccStep(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) throws {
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

/// Cross-interleaved Reed-Solomon (36,32) code over GF(2^8) (field polynomial $11D,
/// generator roots 1, 2, 4 and 8) used for optical-disk sectors: 32 rows of 32 data
/// bytes become 36 rows of 36, with 4 check bytes per column and then per row. Layout
/// and correction counts are those the driver reads back; the arithmetic here is a
/// Peterson decoder that corrects up to two errors per codeword.
enum ReedSolomon {
    private static let tables: (exp: [UInt8], log: [Int]) = {
        var exp = [UInt8](repeating: 0, count: 512), log = [Int](repeating: 0, count: 256)
        var value = 1
        for power in 0..<255 {
            exp[power] = UInt8(value)
            log[value] = power
            value <<= 1
            if value & 0x100 != 0 { value ^= 0x11D }
        }
        for power in 255..<512 { exp[power] = exp[power - 255] }
        return (exp, log)
    }()

    static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.exp[tables.log[Int(a)] + tables.log[Int(b)]]
    }

    static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 ? 0 : tables.exp[tables.log[Int(a)] + 255 - tables.log[Int(b)]]
    }

    private static func power(_ exponent: Int) -> UInt8 { tables.exp[exponent % 255] }

    // (x+1)(x+2)(x+4)(x+8), highest degree first after the implicit leading 1.
    private static let generator: [UInt8] = {
        var poly: [UInt8] = [1]
        for root in [1, 2, 4, 8] as [UInt8] {
            var next = poly + [0]
            for index in poly.indices { next[index + 1] ^= multiply(poly[index], root) }
            poly = next
        }
        return Array(poly.dropFirst())
    }()

    private static func indices(_ offset: Int, _ step: Int) -> [Int] { (0..<36).map { offset + $0 * step } }

    /// Writes the four check bytes of the codeword at `offset` with stride `step`.
    static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        let at = indices(offset, step)
        var remainder: [UInt8] = [0, 0, 0, 0]
        for index in at[0..<32] {
            let feedback = sector[index] ^ remainder[0]
            remainder = Array(remainder.dropFirst()) + [0]
            for term in 0..<4 { remainder[term] ^= multiply(feedback, generator[term]) }
        }
        for term in 0..<4 { sector[at[32 + term]] = remainder[term] }
    }

    /// Corrects the codeword in place: the number of corrected bytes, or nil if it is
    /// uncorrectable.
    static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        let at = indices(offset, step)
        // S_j = c(2^j); byte k is the coefficient of x^(35-k).
        var syndrome: [UInt8] = [0, 0, 0, 0]
        for (k, index) in at.enumerated() where sector[index] != 0 {
            for j in 0..<4 { syndrome[j] ^= multiply(sector[index], power(j * (35 - k))) }
        }
        if syndrome.allSatisfy({ $0 == 0 }) { return 0 }
        let (s0, s1, s2, s3) = (syndrome[0], syndrome[1], syndrome[2], syndrome[3])
        let determinant = multiply(s0, s2) ^ multiply(s1, s1)
        if determinant == 0 {
            // One error: S_{j+1} = S_j * X for its locator X = 2^e.
            guard s0 != 0, s1 != 0 else { return nil }
            let locator = divide(s1, s0)
            guard divide(s2, s1) == locator, divide(s3, s2) == locator else { return nil }
            let position = tables.log[Int(locator)]
            guard position < 36 else { return nil }
            sector[at[35 - position]] ^= s0
            return 1
        }
        // Two errors: X^2 + L1 X + L2 = 0 from S_{j+2} + L1 S_{j+1} + L2 S_j = 0.
        let l1 = divide(multiply(s0, s3) ^ multiply(s1, s2), determinant)
        let l2 = divide(multiply(s1, s3) ^ multiply(s2, s2), determinant)
        let roots = (0..<36).filter { e in
            let x = power(e)
            return multiply(x, x) ^ multiply(l1, x) ^ l2 == 0
        }
        guard roots.count == 2 else { return nil }
        let x1 = power(roots[0]), x2 = power(roots[1])
        let y1 = divide(s1 ^ multiply(s0, x2), x1 ^ x2)
        let y2 = s0 ^ y1
        sector[at[35 - roots[0]]] ^= y1
        sector[at[35 - roots[1]]] ^= y2
        return 2
    }

    /// Encodes in place: 1024 data bytes at the front of a 1296-byte buffer become a full sector.
    static func encodeSector(_ sector: inout [UInt8]) {
        for row in stride(from: 31, to: 0, by: -1) {
            sector.replaceSubrange(36 * row..<36 * row + 32, with: sector[32 * row..<32 * row + 32])
        }
        for column in 0..<32 { encode(&sector, offset: column, step: 36) }
        for row in 0..<36 { encode(&sector, offset: 36 * row, step: 1) }
    }

    /// Decodes in place: rows (uncorrectable rows are left to the columns), then columns; on
    /// success the data is compacted to the front 1024 bytes. Nil if uncorrectable.
    static func decodeSector(_ sector: inout [UInt8]) -> Int? {
        var corrected = 0
        for row in 0..<36 { corrected += decode(&sector, offset: 36 * row, step: 1) ?? 0 }
        for column in 0..<32 {
            guard let count = decode(&sector, offset: column, step: 36) else { return nil }
            corrected += count
        }
        for row in 1..<32 {
            sector.replaceSubrange(32 * row..<32 * row + 32, with: sector[36 * row..<36 * row + 32])
        }
        return corrected
    }
}
