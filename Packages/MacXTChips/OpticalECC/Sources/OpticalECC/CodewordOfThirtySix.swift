// One codeword of an optical block: 32 bytes and the four check bytes that follow them, which let
// one or two wrong bytes among the 36 be found and put right.
//
// Manual: none held of NeXT's. That a codeword is 36 bytes and mends two is what the NeXTcube
//   ROM's test of the block store needs (CLEANROOM_SPEC.md, Part 4). The roots of the code are
//   chosen by the rule of Standard ECMA-153, annex G.3.1: consecutive powers of alpha, as many as
//   there are check bytes, around the middle, which makes the generator read the same both ways.
//   The standard's 16 check bytes have the powers 120 to 135; the four here have 126 to 129.

/// Where a codeword's 36 bytes lie in a block of 36 rows of 36: along a row, or down a column.
struct CodewordPath {
    private let placeOfFirstByte: Int
    private let distanceBetweenBytes: Int

    static func alongRow(_ row: Int) -> CodewordPath {
        CodewordPath(placeOfFirstByte: row * CodewordOfThirtySix.byteCount, distanceBetweenBytes: 1)
    }

    static func downColumn(_ column: Int) -> CodewordPath {
        CodewordPath(placeOfFirstByte: column, distanceBetweenBytes: CodewordOfThirtySix.byteCount)
    }

    func place(ofByte index: Int) -> Int { placeOfFirstByte + index * distanceBetweenBytes }
}

/// A byte of a block that is wrong, and what added to it puts it right.
struct ByteCorrection: Equatable {
    let place: Int
    let difference: UInt8
}

enum CodewordOfThirtySix {
    static let dataByteCount = 32
    static let checkByteCount = 4
    static let byteCount = dataByteCount + checkByteCount

    private typealias Field = GaloisFieldOfBytes
    private static let powerOfFirstRoot = 126

    private static func root(_ index: Int) -> UInt8 { Field.powerOfAlpha(powerOfFirstRoot + index) }

    /// The polynomial with the four roots, less its leading x^4: the coefficients of x^3 down to 1.
    private static let generatorBelowLeadingTerm: [UInt8] = {
        var polynomial: [UInt8] = [1]
        for number in 0..<checkByteCount {
            var multiplied = polynomial + [0]
            for index in polynomial.indices {
                multiplied[index + 1] ^= Field.product(polynomial[index], root(number))
            }
            polynomial = multiplied
        }
        return Array(polynomial.dropFirst())
    }()

    /// Writes the four check bytes behind the 32 bytes that are on the path: what is left when
    /// those, as a polynomial, are divided by the generator.
    static func writeCheckBytes(on path: CodewordPath, of block: inout [UInt8]) {
        var remainder = [UInt8](repeating: 0, count: checkByteCount)
        for index in 0..<dataByteCount {
            let carriedOut = block[path.place(ofByte: index)] ^ remainder[0]
            for position in 0..<checkByteCount {
                let shiftedIn = position + 1 < checkByteCount ? remainder[position + 1] : 0
                remainder[position] = shiftedIn ^ Field.product(carriedOut, generatorBelowLeadingTerm[position])
            }
        }
        for position in 0..<checkByteCount { block[path.place(ofByte: dataByteCount + position)] = remainder[position] }
    }

    /// What the codeword on the path comes to at each of the four roots: all 0 if nothing is wrong.
    static func valuesAtRoots(on path: CodewordPath, of block: [UInt8]) -> [UInt8] {
        var values = [UInt8](repeating: 0, count: checkByteCount)
        for index in 0..<byteCount {
            let byte = block[path.place(ofByte: index)]
            for number in 0..<checkByteCount {
                values[number] = Field.product(values[number], root(number)) ^ byte
            }
        }
        return values
    }

    /// The bytes to change so that the codeword on the path is one again: none, one or two. Nil
    /// if more than two are wrong, as far as that can be told.
    ///
    /// A byte wrong by e, k places before the last, adds f, fX, fX^2 and fX^3 to the four values, X
    /// being alpha^k and f being e times X^126, for the first root is alpha^126.
    static func corrections(on path: CodewordPath, of block: [UInt8]) -> [ByteCorrection]? {
        let values = valuesAtRoots(on: path, of: block)
        if values.allSatisfy({ $0 == 0 }) { return [] }
        let (value0, value1, value2, value3) = (values[0], values[1], values[2], values[3])
        func correction(ofLocator exponent: Int, share: UInt8) -> ByteCorrection {
            ByteCorrection(place: path.place(ofByte: byteCount - 1 - exponent),
                           difference: Field.quotient(share, dividedBy: Field.powerOfAlpha(exponent * powerOfFirstRoot)))
        }

        let determinant = Field.product(value0, value2) ^ Field.product(value1, value1)
        if determinant == 0 {
            // One wrong byte: each value is X times the one before, and the first is f.
            guard value0 != 0, value1 != 0, Field.product(value1, value2) == Field.product(value0, value3) else { return nil }
            let exponent = Field.exponent(of: Field.quotient(value1, dividedBy: value0))
            return exponent < byteCount ? [correction(ofLocator: exponent, share: value0)] : nil
        }
        // Two: their X are the two roots of X^2 + sum X + product.
        let sumOfLocators = Field.quotient(Field.product(value1, value2) ^ Field.product(value0, value3), dividedBy: determinant)
        let productOfLocators = Field.quotient(Field.product(value1, value3) ^ Field.product(value2, value2), dividedBy: determinant)
        let exponents = (0..<byteCount).filter { exponent in
            let locator = Field.powerOfAlpha(exponent)
            return Field.product(locator, locator) ^ Field.product(sumOfLocators, locator) ^ productOfLocators == 0
        }
        guard exponents.count == 2 else { return nil }
        let (firstLocator, secondLocator) = (Field.powerOfAlpha(exponents[0]), Field.powerOfAlpha(exponents[1]))
        let firstShare = Field.quotient(Field.product(value0, secondLocator) ^ value1, dividedBy: firstLocator ^ secondLocator)
        guard firstShare != 0, firstShare != value0 else { return nil }
        return [correction(ofLocator: exponents[0], share: firstShare), correction(ofLocator: exponents[1], share: firstShare ^ value0)]
    }
}
