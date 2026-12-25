// One codeword of an optical block: 32 bytes and the four check bytes that follow them, which let
// one or two wrong bytes among the 36 be found and put right.
//
// Manual: none held. That a codeword is 36 bytes and mends two is what the NeXTcube ROM's test
//   of the block store needs (CLEANROOM_SPEC.md, Part 4); the roots of the code (2 to the powers
//   0 to 3) are an assumption, the one MacXT2's SectorErrorCorrection makes too.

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

    /// The polynomial with the four roots, less its leading x^4: the coefficients of x^3 down to 1.
    private static let generatorBelowLeadingTerm: [UInt8] = {
        var polynomial: [UInt8] = [1]
        for rootExponent in 0..<checkByteCount {
            var multiplied = polynomial + [0]
            for index in polynomial.indices {
                multiplied[index + 1] ^= Field.product(polynomial[index], Field.powerOfTwo(rootExponent))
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
            for rootExponent in 0..<checkByteCount {
                values[rootExponent] = Field.product(values[rootExponent], Field.powerOfTwo(rootExponent)) ^ byte
            }
        }
        return values
    }

    /// The bytes to change so that the codeword on the path is one again: none, one or two. Nil
    /// if more than two are wrong, as far as that can be told.
    ///
    /// A byte wrong by e, k places before the last, adds e, eX, eX^2 and eX^3 to the four values,
    /// X being 2^k.
    static func corrections(on path: CodewordPath, of block: [UInt8]) -> [ByteCorrection]? {
        let values = valuesAtRoots(on: path, of: block)
        if values.allSatisfy({ $0 == 0 }) { return [] }
        let (value0, value1, value2, value3) = (values[0], values[1], values[2], values[3])
        func place(ofLocator exponent: Int) -> Int { path.place(ofByte: byteCount - 1 - exponent) }

        let determinant = Field.product(value0, value2) ^ Field.product(value1, value1)
        if determinant == 0 {
            // One wrong byte: each value is X times the one before, and the first is e.
            guard value0 != 0, value1 != 0, Field.product(value1, value2) == Field.product(value0, value3) else { return nil }
            let exponent = Field.exponent(of: Field.quotient(value1, dividedBy: value0))
            return exponent < byteCount ? [ByteCorrection(place: place(ofLocator: exponent), difference: value0)] : nil
        }
        // Two: their X are the two roots of X^2 + sum X + product.
        let sumOfLocators = Field.quotient(Field.product(value1, value2) ^ Field.product(value0, value3), dividedBy: determinant)
        let productOfLocators = Field.quotient(Field.product(value1, value3) ^ Field.product(value2, value2), dividedBy: determinant)
        let exponents = (0..<byteCount).filter { exponent in
            let locator = Field.powerOfTwo(exponent)
            return Field.product(locator, locator) ^ Field.product(sumOfLocators, locator) ^ productOfLocators == 0
        }
        guard exponents.count == 2 else { return nil }
        let (firstLocator, secondLocator) = (Field.powerOfTwo(exponents[0]), Field.powerOfTwo(exponents[1]))
        let firstDifference = Field.quotient(Field.product(value0, secondLocator) ^ value1, dividedBy: firstLocator ^ secondLocator)
        guard firstDifference != 0, firstDifference != value0 else { return nil }
        return [ByteCorrection(place: place(ofLocator: exponents[0]), difference: firstDifference),
                ByteCorrection(place: place(ofLocator: exponents[1]), difference: firstDifference ^ value0)]
    }
}
