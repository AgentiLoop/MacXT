// Bytes as the 256 elements of a field: adding is exclusive-or, and multiplying is done by adding
// the exponents of the two factors as powers of 2.
//
// Manual: none held. The polynomial that reduces a product ($11D) is an assumption, the one
//   MacXT2's SectorErrorCorrection makes too: the NeXTcube's ROM, the only software that uses
//   these check bytes, cannot tell one field from another. CLEANROOM_SPEC.md, 3.1 and Part 4.

enum GaloisFieldOfBytes {
    private static let reducingPolynomial = 0x11D
    /// Every element but 0 is one of the 255 powers of 2.
    static let countOfPowers = 255

    /// 2 to the power 0 ... 509: twice round, so that the sum of two exponents is found as it is.
    private static let powersOfTwo: [UInt8] = {
        var powers = [UInt8](repeating: 0, count: 2 * countOfPowers)
        var element = 1
        for exponent in 0..<countOfPowers {
            powers[exponent] = UInt8(element)
            powers[exponent + countOfPowers] = UInt8(element)
            element <<= 1
            if element > 0xFF { element ^= reducingPolynomial }
        }
        return powers
    }()

    private static let exponentsOfElements: [Int] = {
        var exponents = [Int](repeating: 0, count: 256)
        for exponent in 0..<countOfPowers { exponents[Int(powersOfTwo[exponent])] = exponent }
        return exponents
    }()

    static func powerOfTwo(_ exponent: Int) -> UInt8 { powersOfTwo[exponent] }

    /// Which power of 2 an element is. 0 is none, and is not to be asked about.
    static func exponent(of element: UInt8) -> Int { exponentsOfElements[Int(element)] }

    static func product(_ first: UInt8, _ second: UInt8) -> UInt8 {
        first == 0 || second == 0 ? 0 : powersOfTwo[exponent(of: first) + exponent(of: second)]
    }

    /// The divisor is never 0 here.
    static func quotient(_ dividend: UInt8, dividedBy divisor: UInt8) -> UInt8 {
        dividend == 0 ? 0 : powersOfTwo[exponent(of: dividend) + countOfPowers - exponent(of: divisor)]
    }
}
