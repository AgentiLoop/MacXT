/// Cross-interleaved Reed-Solomon (36,32) code over GF(2^8) (field polynomial $11D,
/// generator roots 1, 2, 4 and 8) used for optical-disk sectors: 32 rows of 32 data
/// bytes become 36 rows of 36, with 4 check bytes per column and then per row. Layout
/// and correction counts are those the driver reads back; the arithmetic here is a
/// Peterson decoder that corrects up to two errors per codeword.
public enum ReedSolomon {
    private static let tables: (exp: [UInt8], log: [Int]) = {
        var exp = [UInt8](repeating: 0, count: 512), log = [Int](repeating: 0, count: 256)
        var value = 1
        for power in 0..<255 {
            exp[power] = UInt8(value)
            log[value] = power
            value <<= 1
            if value & 0x100 != 0 { value ^= 0x11D }
        }
        for power in 255..<512 { exp[power] = exp[power - 255] }
        return (exp, log)
    }()

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.exp[tables.log[Int(a)] + tables.log[Int(b)]]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 ? 0 : tables.exp[tables.log[Int(a)] + 255 - tables.log[Int(b)]]
    }

    private static func power(_ exponent: Int) -> UInt8 { tables.exp[exponent % 255] }

    // (x+1)(x+2)(x+4)(x+8), highest degree first after the implicit leading 1.
    private static let generator: [UInt8] = {
        var poly: [UInt8] = [1]
        for root in [1, 2, 4, 8] as [UInt8] {
            var next = poly + [0]
            for index in poly.indices { next[index + 1] ^= multiply(poly[index], root) }
            poly = next
        }
        return Array(poly.dropFirst())
    }()

    private static func indices(_ offset: Int, _ step: Int) -> [Int] { (0..<36).map { offset + $0 * step } }

    /// Writes the four check bytes of the codeword at `offset` with stride `step`.
    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        let at = indices(offset, step)
        var remainder: [UInt8] = [0, 0, 0, 0]
        for index in at[0..<32] {
            let feedback = sector[index] ^ remainder[0]
            remainder = Array(remainder.dropFirst()) + [0]
            for term in 0..<4 { remainder[term] ^= multiply(feedback, generator[term]) }
        }
        for term in 0..<4 { sector[at[32 + term]] = remainder[term] }
    }

    /// Corrects the codeword in place: the number of corrected bytes, or nil if it is
    /// uncorrectable.
    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        let at = indices(offset, step)
        // S_j = c(2^j); byte k is the coefficient of x^(35-k).
        var syndrome: [UInt8] = [0, 0, 0, 0]
        for (k, index) in at.enumerated() where sector[index] != 0 {
            for j in 0..<4 { syndrome[j] ^= multiply(sector[index], power(j * (35 - k))) }
        }
        if syndrome.allSatisfy({ $0 == 0 }) { return 0 }
        let (s0, s1, s2, s3) = (syndrome[0], syndrome[1], syndrome[2], syndrome[3])
        let determinant = multiply(s0, s2) ^ multiply(s1, s1)
        if determinant == 0 {
            // One error: S_{j+1} = S_j * X for its locator X = 2^e.
            guard s0 != 0, s1 != 0 else { return nil }
            let locator = divide(s1, s0)
            guard divide(s2, s1) == locator, divide(s3, s2) == locator else { return nil }
            let position = tables.log[Int(locator)]
            guard position < 36 else { return nil }
            sector[at[35 - position]] ^= s0
            return 1
        }
        // Two errors: X^2 + L1 X + L2 = 0 from S_{j+2} + L1 S_{j+1} + L2 S_j = 0.
        let l1 = divide(multiply(s0, s3) ^ multiply(s1, s2), determinant)
        let l2 = divide(multiply(s1, s3) ^ multiply(s2, s2), determinant)
        let roots = (0..<36).filter { e in
            let x = power(e)
            return multiply(x, x) ^ multiply(l1, x) ^ l2 == 0
        }
        guard roots.count == 2 else { return nil }
        let x1 = power(roots[0]), x2 = power(roots[1])
        let y1 = divide(s1 ^ multiply(s0, x2), x1 ^ x2)
        let y2 = s0 ^ y1
        sector[at[35 - roots[0]]] ^= y1
        sector[at[35 - roots[1]]] ^= y2
        return 2
    }

    /// Encodes in place: 1024 data bytes at the front of a 1296-byte buffer become a full sector.
    public static func encodeSector(_ sector: inout [UInt8]) {
        for row in stride(from: 31, to: 0, by: -1) {
            sector.replaceSubrange(36 * row..<36 * row + 32, with: sector[32 * row..<32 * row + 32])
        }
        for column in 0..<32 { encode(&sector, offset: column, step: 36) }
        for row in 0..<36 { encode(&sector, offset: 36 * row, step: 1) }
    }

    /// Decodes in place: rows (uncorrectable rows are left to the columns), then columns; on
    /// success the data is compacted to the front 1024 bytes. Nil if uncorrectable.
    public static func decodeSector(_ sector: inout [UInt8]) -> Int? {
        var corrected = 0
        for row in 0..<36 { corrected += decode(&sector, offset: 36 * row, step: 1) ?? 0 }
        for column in 0..<32 {
            guard let count = decode(&sector, offset: column, step: 36) else { return nil }
            corrected += count
        }
        for row in 1..<32 {
            sector.replaceSubrange(32 * row..<32 * row + 32, with: sector[36 * row..<36 * row + 32])
        }
        return corrected
    }
}
