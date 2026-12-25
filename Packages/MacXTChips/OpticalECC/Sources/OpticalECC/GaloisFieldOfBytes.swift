// Bytes as the 256 elements of a field: adding is exclusive-or, and multiplying is done by adding
// the exponents of the two factors as powers of one element, alpha.
//
// Manual: Standard ECMA-153 (2nd edition, June 1994), "130 mm optical disk cartridges ... using
//   the magneto-optical effect", annex G.2.1: the primitive polynomial x^8 + x^5 + x^3 + x^2 + 1,
//   and alpha = beta^88, beta being a root of it. That NeXT's disks use this field is not known: no
//   document of NeXT's gives one (looked for again on 24 December 2026), and the NeXTcube's ROM,
//   the only software that uses these check bytes, cannot tell. CLEANROOM_SPEC.md, 3.1 and Part 4.
//   No document online gives another either. The polynomial $11D with the roots 0 to 3, which
//   MacXT2 has and calls assumed, is the textbook default (the CD-ROM's field); the one page
//   online that has it for this drive is another emulator's code, taken from the Previous
//   emulator's, and so no source. A specification of NeXT's or Canon's, or one sector of 1296
//   bytes from a real disk, would settle it (CLEANROOM_SPEC.md, 4.1).

enum GaloisFieldOfBytes {
    private static let primitivePolynomial = 0x12D
    /// Alpha is this power of beta, which is the element 2.
    private static let powerOfBetaThatIsAlpha = 88
    /// Every element but 0 is one of the 255 powers of alpha.
    static let countOfPowers = 255

    private static let powersOfAlpha: [UInt8] = {
        var powersOfBeta: [Int] = [1]
        while powersOfBeta.count < countOfPowers {
            let doubled = powersOfBeta.last! << 1
            powersOfBeta.append(doubled > 0xFF ? doubled ^ primitivePolynomial : doubled)
        }
        return (0..<countOfPowers).map { UInt8(powersOfBeta[$0 * powerOfBetaThatIsAlpha % countOfPowers]) }
    }()

    private static let exponentsOfElements: [Int] = {
        var exponents = [Int](repeating: 0, count: 256)
        for exponent in 0..<countOfPowers { exponents[Int(powersOfAlpha[exponent])] = exponent }
        return exponents
    }()

    /// Any exponent from 0 on.
    static func powerOfAlpha(_ exponent: Int) -> UInt8 { powersOfAlpha[exponent % countOfPowers] }

    /// Which power of alpha an element is. 0 is none, and is not to be asked about.
    static func exponent(of element: UInt8) -> Int { exponentsOfElements[Int(element)] }

    static func product(_ first: UInt8, _ second: UInt8) -> UInt8 {
        first == 0 || second == 0 ? 0 : powerOfAlpha(exponent(of: first) + exponent(of: second))
    }

    /// The divisor is never 0 here.
    static func quotient(_ dividend: UInt8, dividedBy divisor: UInt8) -> UInt8 {
        dividend == 0 ? 0 : powerOfAlpha(exponent(of: dividend) + countOfPowers - exponent(of: divisor))
    }
}
