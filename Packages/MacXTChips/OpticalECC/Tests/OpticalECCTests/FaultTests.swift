import Testing
@testable import OpticalECC

/// Multiplication by the definition, not by the module's tables.
private func product(_ a: UInt8, _ b: UInt8) -> UInt8 {
    var a = a, b = b, result: UInt8 = 0
    while b != 0 {
        if b & 1 != 0 { result ^= a }
        a = a & 0x80 != 0 ? a << 1 ^ 0x1D : a << 1
        b >>= 1
    }
    return result
}

/// What an error adds to the four values if its byte stands at a power of x.
private func values(_ change: UInt8, power: Int) -> Fault.Values {
    let x = (0..<power).reduce(UInt8(1)) { value, _ in product(value, 2) }
    let first = product(change, x), second = product(first, x)
    return (change, first, second, product(second, x))
}

private func + (a: Fault.Values, b: Fault.Values) -> Fault.Values { (a.0 ^ b.0, a.1 ^ b.1, a.2 ^ b.2, a.3 ^ b.3) }

@Test func everyErrorOfOneByteIsFound() {
    #expect(Fault((0, 0, 0, 0)) == .none)
    for place in 0..<36 {
        for change in UInt8(1)...255 {
            #expect(Fault(values(change, power: 35 - place)) == .one(.init(place: place, change: change)))
        }
    }
}

@Test func errorsBeforeTheCodewordAreNotMended() {
    for power in 36..<255 {
        #expect(Fault(values(0x5A, power: power)) == .beyondRepair)
        #expect(Fault(values(0x5A, power: power) + values(0x33, power: 7)) == .beyondRepair)
    }
}

@Test func eightCodewordsAreEachTheirOwn() {
    let words = (0..<8).map { word in (0..<36).map { UInt8(truncatingIfNeeded: ($0 + 3) * (word * 37 + 11) ^ word << 5) } }
    var residues = Residues()
    for index in 0..<36 { residues.take(words.reversed().reduce(Eight(0)) { $0 << 8 | Eight($1[index]) }) }
    for (lane, word) in words.enumerated() {
        let (one, two, four, eight) = residues[lane]
        for (root, value) in [(UInt8(1), one), (2, two), (4, four), (8, eight)] {
            #expect(value == word.reduce(UInt8(0)) { product($0, root) ^ $1 })
        }
    }
}

@Test func aRowPastMendingIsMendedByItsColumns() {
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 29 ^ $0 >> 4) }
    var damaged = ReedSolomon.checked(plain)
    for (column, change) in [(0, UInt8(1)), (13, 2), (31, 7)] { damaged[36 * 9 + column] ^= change }
    let row = ReedSolomon.decode(&damaged, offset: 36 * 9, step: 1)
    #expect(row == nil)
    let mended = ReedSolomon.plain(fromChecked: damaged)
    #expect(mended.block == plain && mended.corrected == 3)
}
