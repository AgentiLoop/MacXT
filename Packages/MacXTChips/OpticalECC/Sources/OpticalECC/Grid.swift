// A block with its check bytes: 36 rows of 36, a codeword along every row and down each of the
// first 32 columns. CLEANROOM_SPEC.md, 3.3.

/// The rows, each with four unused bytes at its end, so that it is five times eight columns. Eight
/// are worked on at once, and, with the grid turned over, eight rows.
struct Grid {
    private static let side = Codeword.count
    /// From one row to the next.
    private static let pitch = 40

    private var cells = [UInt8](repeating: 0, count: side * pitch)

    /// Rows of `width` bytes, one after the other; what they do not fill is 0.
    init(_ bytes: [UInt8], width: Int) {
        for row in 0..<(bytes.count / width) {
            cells.withUnsafeMutableBufferPointer { cells in
                bytes.withUnsafeBufferPointer { bytes in
                    (cells.baseAddress! + row * Self.pitch).update(from: bytes.baseAddress! + row * width, count: width)
                }
            }
        }
    }

    /// The first `width` bytes of the first `count` rows.
    func bytes(rows count: Int, width: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: count * width) { bytes, filled in
            cells.withUnsafeBufferPointer { cells in
                for row in 0..<count {
                    (bytes.baseAddress! + row * width).initialize(from: cells.baseAddress! + row * Self.pitch, count: width)
                }
            }
            filled = count * width
        }
    }

    /// Rows for columns.
    private var turned: Grid {
        var turned = self
        turned.cells.withUnsafeMutableBufferPointer { target in
            cells.withUnsafeBufferPointer { source in
                for row in 0..<Self.side {
                    for column in 0..<Self.side { target[column * Self.pitch + row] = source[row * Self.pitch + column] }
                }
            }
        }
        return turned
    }

    /// Of the codewords down the eight columns from `column` on.
    private func residues(from column: Int) -> Residues {
        cells.withUnsafeBytes { cells in
            var residues = Residues()
            for row in 0..<Self.side {
                residues.take(Eight(littleEndian: cells.loadUnaligned(fromByteOffset: row * Self.pitch + column, as: Eight.self)))
            }
            return residues
        }
    }

    // MARK: Check bytes

    /// Those of the columns first, so that the rows' cover them too. The places they go to hold 0.
    mutating func addCheckBytes() {
        fillLastRows()
        var across = turned
        across.fillLastRows()
        self = across.turned
    }

    private mutating func fillLastRows() {
        for column in stride(from: 0, to: Self.pitch, by: 8) {
            for (index, bytes) in residues(from: column).checkBytes.enumerated() {
                let row = (Codeword.dataCount + index) * Self.pitch + column
                cells.withUnsafeMutableBytes { $0.storeBytes(of: bytes.littleEndian, toByteOffset: row, as: Eight.self) }
            }
        }
    }

    // MARK: Mending

    /// Rows first, then the columns of what that leaves. Answers the bytes changed.
    mutating func mend() -> Int {
        var changed = 0
        for (row, fault) in turned.faults(in: Self.side) {
            for repair in fault.repairs { cells[row * Self.pitch + repair.place] ^= repair.change }
            changed += fault.repairs.count
        }
        for (column, fault) in faults(in: Codeword.dataCount) {
            for repair in fault.repairs { cells[repair.place * Self.pitch + column] ^= repair.change }
            changed += fault.repairs.count
        }
        return changed
    }

    /// Those of the first so many columns that are not as they should be.
    private func faults(in columns: Int) -> [(column: Int, fault: Fault)] {
        var faults: [(column: Int, fault: Fault)] = []
        for first in stride(from: 0, to: columns, by: 8) {
            let residues = residues(from: first)
            if residues.areZero { continue }
            for column in first..<min(first + 8, columns) {
                let fault = Fault(residues[column - first])
                if fault != .none { faults.append((column, fault)) }
            }
        }
        return faults
    }
}
