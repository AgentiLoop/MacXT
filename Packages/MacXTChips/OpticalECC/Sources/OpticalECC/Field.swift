// Arithmetic on bytes as elements of GF(2^8): polynomials over GF(2) modulo $11D. Every element but
// 0 is a power of 2, so a product is a sum of exponents. CLEANROOM_SPEC.md, 3.1; the choice of
// polynomial is an assumption (Part 4).

enum Field {
    /// 2 to the power 0 ... 509: twice round, so that a sum of two exponents needs no reduction.
    private static let powers: [UInt8] = {
        var element: UInt8 = 1
        return (0..<510).map { _ in
            defer { element = double(element) }
            return element
        }
    }()
    /// The exponent of every element but 0.
    private static let exponents: [Int] = {
        var exponents = [Int](repeating: 0, count: 256)
        for exponent in 0..<255 { exponents[Int(powers[exponent])] = exponent }
        return exponents
    }()

    private static func double(_ element: UInt8) -> UInt8 { element << 1 ^ (element >> 7) &* 0x1D }

    static func power(_ exponent: Int) -> UInt8 { powers[exponent] }
    /// The power of 2 an element other than 0 is.
    static func exponent(_ element: UInt8) -> Int { exponents[Int(element)] }

    static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : powers[exponent(a) + exponent(b)]
    }

    /// Division by 0 is never asked for here; it leaves the dividend.
    static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? a : powers[exponent(a) + 255 - exponent(b)]
    }
}

/// An element from each of eight codewords, the first in the lowest byte. A plain number and not one of
/// Swift's vectors, whose shifts and exclusive-ors go through the bytes one by one.
typealias Eight = UInt64

extension Eight {
    init(repeating element: UInt8) { self = UInt64(element) &* 0x0101_0101_0101_0101 }

    subscript(lane: Int) -> UInt8 { UInt8(truncatingIfNeeded: self >> UInt64(8 * lane)) }

    /// Every element times 2.
    @inline(__always) var doubled: Eight {
        let high = self & 0x8080_8080_8080_8080
        return (self ^ high) << 1 ^ (high >> 7) &* 0x1D
    }
}
