import Foundation
import Testing
import OpticalECC

@Test func aBlockKeepsItsRowsAndComesBackWhole() {
    let (plain, checked) = checkedTestBlock(multiplier: 7)
    #expect(checked.count == 1296)
    // Each row of the block starts a row of 36.
    for row in 0..<32 { #expect(Array(checked[(row * 36)..<(row * 36 + 32)]) == Array(plain[(row * 32)..<(row * 32 + 32)])) }
    let clean = OpticalBlockCode.removingCheckBytes(correcting: checked)
    #expect(clean.correctedByteCount == 0 && clean.plainBlock == plain)

    var damaged = checked
    damaged[5] ^= 0x55; damaged[40] ^= 0x01; damaged[700] ^= 0xFF; damaged[701] ^= 0x10
    let corrected = OpticalBlockCode.removingCheckBytes(correcting: damaged)
    #expect(corrected.correctedByteCount == 4 && corrected.plainBlock == plain)
}

/// What the NeXTcube's ROM does to a block in its power-on test (Rev 2.5 v66 at $010039AC):
/// eight single bytes, and 32 bytes in a run.
func damageAsTheROMDoes(_ block: inout [UInt8]) {
    block[1] = ~block[1]
    block[50] &+= 1
    block[100] = ~block[100] &- 100
    block[200] &-= 1
    block[777] = ~block[777]
    block[890] &+= 23
    block[1111] = block[1110] &+ 39
    block[1290] &+= 22
    for index in 533..<565 {
        let remainder = Int32(bitPattern: ~UInt32(block[index])) % 47
        block[index] = UInt8(truncatingIfNeeded: remainder + 37)
    }
}

/// The ROM fails with code 84 unless the count is 36, and with 86 unless the block comes back.
@Test func theROMsDamageIsPutRightAndCountsThirtySix() {
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0) }
    var damaged = OpticalBlockCode.addingCheckBytes(to: plain)
    damageAsTheROMDoes(&damaged)
    let corrected = OpticalBlockCode.removingCheckBytes(correcting: damaged)
    #expect(corrected.correctedByteCount == 36)
    #expect(corrected.plainBlock == plain)
}

/// Three wrong bytes in a row are past the row, and one each for their three columns.
@Test func whatARowCannotPutRightItsColumnsDo() {
    let (plain, checked) = checkedTestBlock()
    var damaged = checked
    for (column, difference) in [(0, UInt8(1)), (13, 2), (31, 7)] { damaged[36 * 9 + column] ^= difference }
    let corrected = OpticalBlockCode.removingCheckBytes(correcting: damaged)
    #expect(corrected.plainBlock == plain && corrected.correctedByteCount == 3)
}

/// Two wrong bytes in each of three columns are past no column; in three rows of three they are
/// past rows and columns alike, and the rest of the block is still put right.
@Test func whatNeitherCanPutRightIsLeft() {
    let (plain, checked) = checkedTestBlock(multiplier: 5)
    var damaged = checked
    for place in [0, 1, 2, 36, 37, 38, 72, 73, 74] { damaged[place] ^= 0x81 }
    damaged[36 * 20 + 7] ^= 0x10
    let corrected = OpticalBlockCode.removingCheckBytes(correcting: damaged)
    #expect(corrected.plainBlock != plain)
    #expect(Array(corrected.plainBlock[(32 * 3)...]) == Array(plain[(32 * 3)...]))
}

/// The columns' check bytes are counted when put right, the rows' are not.
@Test func theRowsOwnCheckBytesAreNotCounted() {
    let (plain, checked) = checkedTestBlock()
    var inColumnCheckBytes = checked, inRowCheckBytes = checked
    inColumnCheckBytes[36 * 33 + 5] ^= 0x44
    inRowCheckBytes[36 * 5 + 33] ^= 0x44
    #expect(OpticalBlockCode.removingCheckBytes(correcting: inColumnCheckBytes).correctedByteCount == 1)
    let uncounted = OpticalBlockCode.removingCheckBytes(correcting: inRowCheckBytes)
    #expect(uncounted.correctedByteCount == 0 && uncounted.plainBlock == plain)
}
