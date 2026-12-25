import Testing
@testable import OpticalECC

/// Multiplication by its definition, a shift and an exclusive-or for each bit, not by the module's tables.
func productByDefinition(_ first: UInt8, _ second: UInt8) -> UInt8 {
    var shifted = first, remaining = second, result: UInt8 = 0
    while remaining != 0 {
        if remaining & 1 != 0 { result ^= shifted }
        shifted = shifted & 0x80 != 0 ? shifted << 1 ^ 0x1D : shifted << 1
        remaining >>= 1
    }
    return result
}

/// A block with check bytes whose 1024 bytes are no simple pattern.
func checkedTestBlock(multiplier: Int = 29) -> (plain: [UInt8], checked: [UInt8]) {
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* multiplier ^ $0 >> 4) }
    return (plain, OpticalBlockCode.addingCheckBytes(to: plain))
}

@Test func fieldArithmeticIsThatOfTheDefinition() {
    for first in UInt8.min...UInt8.max {
        for second in UInt8.min...UInt8.max {
            #expect(GaloisFieldOfBytes.product(first, second) == productByDefinition(first, second))
            if second != 0 {
                #expect(GaloisFieldOfBytes.product(GaloisFieldOfBytes.quotient(first, dividedBy: second), second) == first)
            }
        }
    }
}

@Test func checkBytesOfALoneOneAreTheGenerator() {
    // (x + 1)(x + 2)(x + 4)(x + 8) = x^4 + $0F x^3 + $36 x^2 + $78 x + $40.
    var block = [UInt8](repeating: 0, count: OpticalBlockCode.checkedByteCount)
    block[31] = 1
    CodewordOfThirtySix.writeCheckBytes(on: .alongRow(0), of: &block)
    #expect(Array(block[32..<36]) == [0x0F, 0x36, 0x78, 0x40])
}

@Test func everyRowAndColumnOfABlockHasTheFourRoots() {
    let checked = checkedTestBlock().checked
    for index in 0..<36 {
        for path in [CodewordPath.alongRow(index), .downColumn(index)] {
            for root: UInt8 in [1, 2, 4, 8] {
                let value = (0..<36).reduce(UInt8(0)) { productByDefinition($0, root) ^ checked[path.place(ofByte: $1)] }
                #expect(value == 0)
            }
            #expect(CodewordOfThirtySix.corrections(on: path, of: checked) == [])
        }
    }
}

@Test func everyWrongByteOfACodewordIsFound() {
    let checked = checkedTestBlock().checked
    let path = CodewordPath.downColumn(17)
    for index in 0..<36 {
        for difference in UInt8(1)...255 {
            var damaged = checked
            damaged[path.place(ofByte: index)] ^= difference
            #expect(CodewordOfThirtySix.corrections(on: path, of: damaged) == [ByteCorrection(place: path.place(ofByte: index), difference: difference)])
        }
    }
}

@Test func everyTwoWrongBytesOfACodewordAreFound() {
    let checked = checkedTestBlock().checked
    let path = CodewordPath.alongRow(3)
    for first in 0..<35 {
        for second in (first + 1)..<36 {
            // Equal differences as well: the first of the four values is then 0.
            for (firstDifference, secondDifference) in [(UInt8(0xA5), UInt8(0x3C)), (0xD3, 0xD3)] {
                var damaged = checked
                damaged[path.place(ofByte: first)] ^= firstDifference
                damaged[path.place(ofByte: second)] ^= secondDifference
                let corrections = CodewordOfThirtySix.corrections(on: path, of: damaged) ?? []
                #expect(corrections.count == 2)
                for correction in corrections { damaged[correction.place] ^= correction.difference }
                #expect(damaged == checked)
            }
        }
    }
}

@Test func threeWrongBytesAreNotTakenForFewer() {
    var damaged = checkedTestBlock().checked
    let path = CodewordPath.alongRow(9)
    for (index, difference) in [(0, UInt8(1)), (13, 2), (31, 7)] { damaged[path.place(ofByte: index)] ^= difference }
    #expect(CodewordOfThirtySix.corrections(on: path, of: damaged) == nil)
}
