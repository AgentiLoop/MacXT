// Manual: none held by the project for the check bytes of a NeXT optical block. The arithmetic is
//   Reed-Solomon's over GF(2^8); what the NeXTcube's ROM settles of the block's layout, and what
//   is assumed, is in this package's CLEANROOM_SPEC.md, "Evidence".

public enum ReedSolomon {
    /// α^k over GF(2^8) mod x^8+x^4+x^3+x^2+1 ($11D), written out twice (k in 0..<510) so the
    /// sum of two logarithms, or a difference lifted by 255, indexes it with no `% 255`.
    private static let antilogarithmTable: [UInt8] = {
        var table = [UInt8](repeating: 1, count: 510)
        var fieldElement: UInt16 = 1
        for exponent in 0..<255 {
            table[exponent] = UInt8(fieldElement)
            table[exponent + 255] = UInt8(fieldElement)
            fieldElement <<= 1
            if fieldElement & 0x100 != 0 { fieldElement ^= 0x11D }
        }
        return table
    }()
    /// log_α of each nonzero byte; entry 0 is 0, which makes `divide(a, 0)` answer `a`.
    private static let logarithmTable: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for exponent in 0..<255 { table[Int(antilogarithmTable[exponent])] = exponent }
        return table
    }()

    /// The check-byte generator's four coefficients after the leading one.
    private static let generatorCoefficients: [UInt8] = [0x0F, 0x36, 0x78, 0x40]
    /// Every byte times each generator coefficient, 256 bytes per coefficient: one feedback step
    /// of the encoder is four lookups instead of four logarithm multiplications.
    private static let generatorProductTable: [UInt8] = generatorCoefficients.flatMap { coefficient in
        (0...255).map { multiply(UInt8($0), coefficient) }
    }
    /// Every byte times α^1, α^2 and α^3, 256 bytes per power: the evaluation points of the
    /// syndromes (α^0 = 1 needs no table).
    private static let syndromeRootProductTable: [UInt8] = (1...3).flatMap { exponent in
        (0...255).map { multiply(UInt8($0), antilogarithmTable[exponent]) }
    }

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        guard a != 0 && b != 0 else { return 0 }
        return antilogarithmTable[logarithmTable[Int(a)] + logarithmTable[Int(b)]]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        guard a != 0 else { return 0 }
        return antilogarithmTable[logarithmTable[Int(a)] - logarithmTable[Int(b)] + 255]
    }

    /// The four check bytes of the 32 data bytes at `offset`, `offset + step`, …: the remainder of
    /// a linear-feedback shift register held in four locals (no array per byte).
    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        let productTable = generatorProductTable
        var remainderByte0: UInt8 = 0, remainderByte1: UInt8 = 0, remainderByte2: UInt8 = 0, remainderByte3: UInt8 = 0
        for dataIndex in 0..<32 {
            let feedback = Int(sector[offset + dataIndex * step] ^ remainderByte0)
            remainderByte0 = remainderByte1 ^ productTable[feedback]
            remainderByte1 = remainderByte2 ^ productTable[256 + feedback]
            remainderByte2 = remainderByte3 ^ productTable[512 + feedback]
            remainderByte3 = productTable[768 + feedback]
        }
        sector[offset + 32 * step] = remainderByte0
        sector[offset + 33 * step] = remainderByte1
        sector[offset + 34 * step] = remainderByte2
        sector[offset + 35 * step] = remainderByte3
    }

    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        // Horner's rule at α^0..α^3, all four syndromes in one pass, each in a local.
        let rootProductTable = syndromeRootProductTable
        var syndromeAtAlpha0: UInt8 = 0, syndromeAtAlpha1: UInt8 = 0
        var syndromeAtAlpha2: UInt8 = 0, syndromeAtAlpha3: UInt8 = 0
        for codewordIndex in 0..<36 {
            let receivedByte = sector[offset + codewordIndex * step]
            syndromeAtAlpha0 ^= receivedByte
            syndromeAtAlpha1 = rootProductTable[Int(syndromeAtAlpha1)] ^ receivedByte
            syndromeAtAlpha2 = rootProductTable[256 + Int(syndromeAtAlpha2)] ^ receivedByte
            syndromeAtAlpha3 = rootProductTable[512 + Int(syndromeAtAlpha3)] ^ receivedByte
        }
        let s0 = syndromeAtAlpha0, s1 = syndromeAtAlpha1, s2 = syndromeAtAlpha2, s3 = syndromeAtAlpha3
        if s0 | s1 | s2 | s3 == 0 { return 0 }
        let determinant = multiply(s0, s2) ^ multiply(s1, s1)
        if determinant == 0 {
            guard s0 != 0 && s1 != 0 else { return nil }
            let locator = divide(s1, s0)
            guard divide(s2, s1) == locator && divide(s3, s2) == locator else { return nil }
            let exponent = logarithmTable[Int(locator)]
            guard exponent < 36 else { return nil }
            sector[offset + (35 - exponent) * step] ^= s0
            return 1
        }
        let linearCoefficient = divide(multiply(s0, s3) ^ multiply(s1, s2), determinant)
        let constantCoefficient = divide(multiply(s1, s3) ^ multiply(s2, s2), determinant)
        // Chien search over the 36 positions a codeword has; a quadratic has at most two roots.
        var firstRootExponent = -1, secondRootExponent = -1
        for exponent in 0..<36 {
            let x = antilogarithmTable[exponent]
            guard multiply(x, x) ^ multiply(linearCoefficient, x) ^ constantCoefficient == 0 else { continue }
            if firstRootExponent < 0 { firstRootExponent = exponent } else { secondRootExponent = exponent; break }
        }
        guard secondRootExponent >= 0 else { return nil }
        let x1 = antilogarithmTable[firstRootExponent], x2 = antilogarithmTable[secondRootExponent]
        let y1 = divide(s1 ^ multiply(s0, x2), x1 ^ x2)
        sector[offset + (35 - firstRootExponent) * step] ^= y1
        sector[offset + (35 - secondRootExponent) * step] ^= s0 ^ y1
        return 2
    }

    /// A block as the system has it is 32 rows of 32 bytes; with its check bytes, 36 rows of 36.
    public static let plainBytes = 32 * 32, checkedBytes = 36 * 36

    /// The block with its check bytes: each row of the block starts a row of 36, four check
    /// bytes stand below each of the 32 columns, and four end each of the 36 rows.
    public static func checked(_ plain: [UInt8]) -> [UInt8] {
        precondition(plain.count == plainBytes)
        var block = [UInt8](repeating: 0, count: checkedBytes)
        for row in 0..<32 {
            block.replaceSubrange((row * 36)..<(row * 36 + 32), with: plain[(row * 32)..<(row * 32 + 32)])
        }
        for column in 0..<32 { encode(&block, offset: column, step: 36) }
        for row in 0..<36 { encode(&block, offset: row * 36, step: 1) }
        return block
    }

    /// The block without its check bytes, after every row and then every column of the block
    /// has been put right where its check bytes allow, and how many bytes that changed. A row
    /// or column with more wrong than its check bytes can mend is left as it is.
    public static func plain(fromChecked checked: [UInt8]) -> (block: [UInt8], corrected: Int) {
        precondition(checked.count == checkedBytes)
        var mendedBlock = checked
        var correctedByteCount = 0
        for row in 0..<36 { correctedByteCount += decode(&mendedBlock, offset: row * 36, step: 1) ?? 0 }
        for column in 0..<32 { correctedByteCount += decode(&mendedBlock, offset: column, step: 36) ?? 0 }
        var plainBlock = [UInt8]()
        plainBlock.reserveCapacity(plainBytes)
        for row in 0..<32 { plainBlock += mendedBlock[(row * 36)..<(row * 36 + 32)] }
        return (plainBlock, correctedByteCount)
    }
}
