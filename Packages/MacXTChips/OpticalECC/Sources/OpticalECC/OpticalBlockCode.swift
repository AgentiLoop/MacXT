// The error-correcting code around a 1024-byte block of an optical disk: 32 rows of 32 bytes,
// made 36 rows of 36 by four check bytes behind every row and below every column.
//
// This file is what the storage processor uses: a block with its check bytes, and a block put
// right by them. CodewordOfThirtySix.swift is one row or column, GaloisFieldOfBytes.swift the
// arithmetic.
//
// Manual: none held. Written after MacXT2's SectorErrorCorrection, whose source is the NeXTcube
//   ROM's test of the block store (Rev 2.5 v66, at $0100381A as MacXT2 cites it): it turns 1024
//   bytes into 1296, damages 40 of them and wants the 1024 back with a count of 36. As 36 rows
//   of 36 the damage is at most two bytes in any column, which four check bytes put right, and
//   36 of the 40 lie outside the rows' own check bytes. What the ROM cannot tell, the field and
//   the roots, is taken from the standard for magneto-optical disks, ECMA-153: check bytes may
//   differ from a real NeXT disk's. The 1296 bytes are also what BYTE's article on the machine
//   (November 1988, from p. 168) gives for the chip's buffers. CLEANROOM_SPEC.md, Part 4.
//   No document found online names the field, the roots or where the check bytes lie (searched
//   again on 24 December 2026; CLEANROOM_SPEC.md, 4.1): they stay assumed.

public enum OpticalBlockCode {
    /// A block as the system has it, and with its check bytes.
    public static let plainByteCount = dataRowLength * dataRowLength
    public static let checkedByteCount = rowLength * rowLength

    private static let rowLength = CodewordOfThirtySix.byteCount
    private static let dataRowLength = CodewordOfThirtySix.dataByteCount
    /// Looking through all columns and rows is given up after so many times.
    private static let mostRoundsOfCorrection = 8

    private static func placeInCheckedBlock(ofPlainByte index: Int) -> Int {
        index / dataRowLength * rowLength + index % dataRowLength
    }

    /// The block's rows, each followed by its check bytes, and then four rows of the columns'.
    public static func addingCheckBytes(to plainBlock: [UInt8]) -> [UInt8] {
        precondition(plainBlock.count == plainByteCount)
        var checkedBlock = [UInt8](repeating: 0, count: checkedByteCount)
        for (index, byte) in plainBlock.enumerated() { checkedBlock[placeInCheckedBlock(ofPlainByte: index)] = byte }
        for row in 0..<dataRowLength { CodewordOfThirtySix.writeCheckBytes(on: .alongRow(row), of: &checkedBlock) }
        for column in 0..<rowLength { CodewordOfThirtySix.writeCheckBytes(on: .downColumn(column), of: &checkedBlock) }
        return checkedBlock
    }

    /// The block out of one with check bytes, and how many wrong bytes were put right, not
    /// counting the rows' own check bytes. Every column is looked at and then every row, again
    /// and again until nothing more changes: what one cannot put right the other may.
    public static func removingCheckBytes(correcting checkedBlock: [UInt8]) -> (plainBlock: [UInt8], correctedByteCount: Int) {
        precondition(checkedBlock.count == checkedByteCount)
        var block = checkedBlock
        var correctedByteCount = 0
        let everyColumnThenEveryRow = (0..<rowLength).map(CodewordPath.downColumn) + (0..<rowLength).map(CodewordPath.alongRow)
        for _ in 0..<mostRoundsOfCorrection {
            var changedAnything = false
            for path in everyColumnThenEveryRow {
                for correction in CodewordOfThirtySix.corrections(on: path, of: block) ?? [] {
                    block[correction.place] ^= correction.difference
                    if correction.place % rowLength < dataRowLength { correctedByteCount += 1 }
                    changedAnything = true
                }
            }
            if !changedAnything { break }
        }
        let plainBlock = (0..<plainByteCount).map { block[placeInCheckedBlock(ofPlainByte: $0)] }
        return (plainBlock, correctedByteCount)
    }
}
