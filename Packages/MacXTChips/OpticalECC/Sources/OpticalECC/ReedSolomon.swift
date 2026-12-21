// Optical block model: CLEANROOM_SPEC.md, Parts 3 and 4.
// The field and layout remain compatibility assumptions, not verified drive-format facts.

public enum ReedSolomon {
    private static let dataCount = 32
    private static let checkCount = 4
    private static let wordCount = dataCount + checkCount

    // Polynomial-basis multiplication. Build a byte-pair table without logarithms.
    private static let products: [UInt8] = (0..<256).flatMap { left in
        (0..<256).map { right in
            var a = left, b = right, result = 0
            for _ in 0..<8 {
                if b & 1 != 0 { result ^= a }
                b >>= 1
                a <<= 1
                if a & 0x100 != 0 { a ^= 0x11D }
            }
            return UInt8(result)
        }
    }

    private static let reciprocals: [UInt8] = (0..<256).map { value in
        guard value != 0 else { return 1 } // Preserve the public divide(a, 0) contract.
        return UInt8((1..<256).first { products[value * 256 + $0] == 1 }!)
    }

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        products[Int(a) * 256 + Int(b)]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        multiply(a, reciprocals[Int(b)])
    }

    // Expand the documented factors instead of storing unexplained check coefficients.
    private static let roots: [UInt8] = [1, 2, 4, 8]
    private static let generator: [UInt8] = roots.reduce([UInt8(1)]) { polynomial, root in
        var next = [UInt8](repeating: 0, count: polynomial.count + 1)
        for (index, coefficient) in polynomial.enumerated() {
            next[index] ^= coefficient
            next[index + 1] ^= multiply(coefficient, root)
        }
        return next
    }

    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        var dividend = (0..<dataCount).map { sector[offset + $0 * step] }
        dividend += [UInt8](repeating: 0, count: checkCount)
        for index in 0..<dataCount {
            let leading = dividend[index]
            for term in generator.indices {
                dividend[index + term] ^= multiply(leading, generator[term])
            }
        }
        for index in dataCount..<wordCount { sector[offset + index * step] = dividend[index] }
    }

    // Each column is the four root evaluations of a unit error at that byte position.
    private static let checks: [[UInt8]] = (0..<wordCount).map { position in
        roots.map { root in
            (0..<(wordCount - 1 - position)).reduce(UInt8(1)) { value, _ in multiply(value, root) }
        }
    }

    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        var residual = [UInt8](repeating: 0, count: checkCount)
        for position in 0..<wordCount {
            let byte = sector[offset + position * step]
            for equation in 0..<checkCount {
                residual[equation] ^= multiply(byte, checks[position][equation])
            }
        }
        if residual.allSatisfy({ $0 == 0 }) { return 0 }

        // Try supports of size one, then two. Solve their first two equations and
        // require all four equations before changing the caller's buffer.
        for first in 0..<wordCount {
            if (0..<checkCount).allSatisfy({ multiply(residual[0], checks[first][$0]) == residual[$0] }) {
                sector[offset + first * step] ^= residual[0]
                return 1
            }
        }
        for first in 0..<(wordCount - 1) {
            for second in (first + 1)..<wordCount {
                let a = divide(residual[1] ^ multiply(residual[0], checks[second][1]),
                               checks[first][1] ^ checks[second][1])
                let b = residual[0] ^ a
                guard a != 0, b != 0 else { continue }
                guard (2..<checkCount).allSatisfy({
                    multiply(a, checks[first][$0]) ^ multiply(b, checks[second][$0]) == residual[$0]
                }) else { continue }
                sector[offset + first * step] ^= a
                sector[offset + second * step] ^= b
                return 2
            }
        }
        return nil
    }

    public static let plainBytes = dataCount * dataCount
    public static let checkedBytes = wordCount * wordCount

    public static func checked(_ plain: [UInt8]) -> [UInt8] {
        precondition(plain.count == plainBytes)
        var block = [UInt8](repeating: 0, count: checkedBytes)
        for index in plain.indices { block[index / dataCount * wordCount + index % dataCount] = plain[index] }
        for column in 0..<dataCount { encode(&block, offset: column, step: wordCount) }
        for row in 0..<wordCount { encode(&block, offset: row * wordCount, step: 1) }
        return block
    }

    public static func plain(fromChecked checked: [UInt8]) -> (block: [UInt8], corrected: Int) {
        precondition(checked.count == checkedBytes)
        var block = checked
        var corrected = 0
        for row in 0..<wordCount { corrected += decode(&block, offset: row * wordCount, step: 1) ?? 0 }
        for column in 0..<dataCount { corrected += decode(&block, offset: column, step: wordCount) ?? 0 }
        let payload = (0..<plainBytes).map { block[$0 / dataCount * wordCount + $0 % dataCount] }
        return (payload, corrected)
    }
}

