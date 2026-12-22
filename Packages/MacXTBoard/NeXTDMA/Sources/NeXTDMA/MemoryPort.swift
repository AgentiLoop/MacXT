// The channels' way into main memory. A transfer names a run of bus addresses; the banks fitted
// decide which pieces of the backing array, if any, stand behind it. Whole pieces are copied at
// once whatever the banks. CLEANROOM_SPEC.md, 3.8.

struct MemoryPort {
    /// Nil for flat memory.
    var banks: RAMBanks? {
        didSet {
            isWhole = banks?.isFull ?? true
            reach = banks?.addressBytes ?? .max
        }
    }
    /// Every offset is its own index: flat memory, or four full banks. Kept beside the banks, with
    /// their reach, because every byte of every transfer asks.
    private var isWhole = true
    private var reach = Int.max
    /// How often memory was written (wrapping).
    private(set) var stores = 0
    private var low = Int.max, high = 0

    /// The offset of a run of addresses, or nil if any of it is not main memory. An empty run may
    /// lie at the very end.
    func locate(_ address: UInt32, _ count: Int, in capacity: Int) -> Int? {
        guard address >= DMAController.ramBase else { return nil }
        let offset = Int(address - DMAController.ramBase)
        let end = min(capacity, reach)
        return offset <= end && count <= end - offset ? offset : nil
    }

    // MARK: Bytes

    func byte(at offset: Int, of ram: [UInt8]) -> UInt8 {
        guard let index = stretch(at: offset, upTo: 1).index else { return Self.nothing(at: offset) }
        return ram[index]
    }

    mutating func put(_ byte: UInt8, at offset: Int, in ram: inout [UInt8]) {
        guard let index = stretch(at: offset, upTo: 1).index else { return }
        ram[index] = byte
        note(index, 1)
    }

    // MARK: Runs

    func append(_ range: Range<Int>, of ram: [UInt8], to bytes: inout [UInt8]) {
        var offset = range.lowerBound
        while offset < range.upperBound {
            let (index, length) = stretch(at: offset, upTo: range.upperBound - offset)
            if let index {
                bytes.append(contentsOf: ram[index..<(index + length)])
            } else {
                bytes.append(contentsOf: (offset..<(offset + length)).lazy.map(Self.nothing))
            }
            offset += length
        }
    }

    mutating func put(_ bytes: ArraySlice<UInt8>, at offset: Int, in ram: inout [UInt8]) {
        var offset = offset, rest = bytes
        while !rest.isEmpty {
            let (index, length) = stretch(at: offset, upTo: rest.count)
            if let index {
                ram.replaceSubrange(index..<(index + length), with: rest.prefix(length))
                note(index, length)
            }
            rest = rest.dropFirst(length)
            offset += length
        }
    }

    // MARK: Lines

    // A line stays within one quad longword, and mirrors and banks begin on megabytes: one
    // stretch always holds it.

    mutating func unload(_ line: inout Quadword, _ length: Int, at offset: Int, in ram: inout [UInt8]) {
        guard let index = stretch(at: offset, upTo: length).index else { return line.dropFirst(length) }
        line.unload(length, into: &ram, at: index)
        note(index, length)
    }

    func load(_ line: inout Quadword, _ length: Int, at offset: Int, of ram: [UInt8]) {
        if let index = stretch(at: offset, upTo: length).index {
            line.load(length, from: ram, at: index)
        } else {
            for step in 0..<length { line.append(Self.nothing(at: offset + step)) }
        }
    }

    // MARK: What was written

    /// The least span that holds everything written since the last call.
    mutating func takeWritten() -> Range<Int>? {
        defer { (low, high) = (.max, 0) }
        return low < high ? low..<high : nil
    }

    private mutating func note(_ index: Int, _ length: Int) {
        stores &+= 1
        low = min(low, index)
        high = max(high, index + length)
    }

    @inline(__always) private func stretch(at offset: Int, upTo count: Int) -> (index: Int?, length: Int) {
        isWhole ? (offset, count) : banks!.stretch(at: offset, upTo: count)
    }

    /// What an empty bank reads as.
    private static func nothing(at offset: Int) -> UInt8 {
        RAMBanks.emptyByte(at: DMAController.ramBase + UInt32(offset))
    }
}
