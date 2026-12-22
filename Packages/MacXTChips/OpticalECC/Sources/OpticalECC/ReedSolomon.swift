// The check bytes of an optical block, and the mending of a block by them.
//
// This file is what the storage processor uses. Field.swift is the arithmetic, Residues.swift what
// is wrong with a codeword and how to put it right, and Grid.swift the block's codewords, all the
// rows or all the columns at once.
//
// Manual: none held. Optical block model: CLEANROOM_SPEC.md, Parts 3 and 4. The field and layout
// remain compatibility assumptions, not verified drive-format facts.

public enum ReedSolomon {
    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 { Field.multiply(a, b) }
    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 { Field.divide(a, b) }

    // MARK: One codeword

    /// Writes the last four bytes of the codeword found at `offset`, `offset + step`, ...
    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        var residues = Residues()
        for index in 0..<Codeword.dataCount { residues.take(Eight(repeating: sector[offset + index * step])) }
        for _ in 0..<Codeword.checkCount { residues.take(0) }
        for (index, byte) in residues.checkBytes.enumerated() { sector[offset + (Codeword.dataCount + index) * step] = byte[0] }
    }

    /// Puts a codeword right in place. Answers how many bytes that took; nil, with nothing
    /// changed, if one or two are not enough.
    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        var residues = Residues()
        for index in 0..<Codeword.count { residues.take(Eight(repeating: sector[offset + index * step])) }
        let fault = Fault(residues[0])
        if fault == .beyondRepair { return nil }
        for repair in fault.repairs { sector[offset + repair.place * step] ^= repair.change }
        return fault.repairs.count
    }

    // MARK: A block

    /// 32 rows of 32 as the system has them, and 36 of 36 with the check bytes.
    public static let plainBytes = Codeword.dataCount * Codeword.dataCount
    public static let checkedBytes = Codeword.count * Codeword.count

    public static func checked(_ plain: [UInt8]) -> [UInt8] {
        precondition(plain.count == plainBytes)
        var grid = Grid(plain, width: Codeword.dataCount)
        grid.addCheckBytes()
        return grid.bytes(rows: Codeword.count, width: Codeword.count)
    }

    public static func plain(fromChecked checked: [UInt8]) -> (block: [UInt8], corrected: Int) {
        precondition(checked.count == checkedBytes)
        var grid = Grid(checked, width: Codeword.count)
        let corrected = grid.mend()
        return (grid.bytes(rows: Codeword.dataCount, width: Codeword.dataCount), corrected)
    }
}
