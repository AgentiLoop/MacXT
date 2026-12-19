// Manual: none held by the project for the check bytes of a NeXT optical block. The arithmetic is
//   Reed-Solomon's over GF(2^8); what the NeXTcube's ROM settles of the block's layout, and what
//   is assumed, is in this package's CLEANROOM_SPEC.md, "Evidence".

public enum ReedSolomon {
    private static let powers: [UInt8] = {
        var result = [UInt8](repeating: 1, count: 255)
        var value: UInt16 = 1
        for exponent in 0..<255 {
            result[exponent] = UInt8(value)
            value <<= 1
            if value & 0x100 != 0 { value ^= 0x11D }
        }
        return result
    }()
    private static let logarithms: [Int] = {
        var result = [Int](repeating: 0, count: 256)
        for exponent in powers.indices { result[Int(powers[exponent])] = exponent }
        return result
    }()

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        guard a != 0 && b != 0 else { return 0 }
        return powers[(logarithms[Int(a)] + logarithms[Int(b)]) % 255]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        guard a != 0 else { return 0 }
        return powers[(logarithms[Int(a)] - logarithms[Int(b)] + 255) % 255]
    }

    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        var remainder = [UInt8](repeating: 0, count: 4)
        for index in 0..<32 {
            let leading = sector[offset + index * step] ^ remainder[0]
            remainder = [remainder[1] ^ multiply(leading, 0x0F),
                         remainder[2] ^ multiply(leading, 0x36),
                         remainder[3] ^ multiply(leading, 0x78),
                         multiply(leading, 0x40)]
        }
        for index in 0..<4 { sector[offset + (32 + index) * step] = remainder[index] }
    }

    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        var syndrome = [UInt8](repeating: 0, count: 4)
        for index in 0..<36 {
            let byte = sector[offset + index * step]
            for root in 0..<4 { syndrome[root] = multiply(syndrome[root], powers[root]) ^ byte }
        }
        if syndrome.allSatisfy({ $0 == 0 }) { return 0 }
        let s0 = syndrome[0], s1 = syndrome[1], s2 = syndrome[2], s3 = syndrome[3]
        let determinant = multiply(s0, s2) ^ multiply(s1, s1)
        if determinant == 0 {
            guard s0 != 0 && s1 != 0 else { return nil }
            let locator = divide(s1, s0)
            guard divide(s2, s1) == locator && divide(s3, s2) == locator else { return nil }
            let exponent = logarithms[Int(locator)]
            guard exponent < 36 else { return nil }
            sector[offset + (35 - exponent) * step] ^= s0
            return 1
        }
        let linear = divide(multiply(s0, s3) ^ multiply(s1, s2), determinant)
        let constant = divide(multiply(s1, s3) ^ multiply(s2, s2), determinant)
        let roots = (0..<36).filter {
            let x = powers[$0]
            return multiply(x, x) ^ multiply(linear, x) ^ constant == 0
        }
        guard roots.count == 2 else { return nil }
        let x1 = powers[roots[0]], x2 = powers[roots[1]]
        let y1 = divide(s1 ^ multiply(s0, x2), x1 ^ x2)
        sector[offset + (35 - roots[0]) * step] ^= y1
        sector[offset + (35 - roots[1]) * step] ^= s0 ^ y1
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
        var block = checked
        var corrected = 0
        for row in 0..<36 { corrected += decode(&block, offset: row * 36, step: 1) ?? 0 }
        for column in 0..<32 { corrected += decode(&block, offset: column, step: 36) ?? 0 }
        return ((0..<32).flatMap { block[($0 * 36)..<($0 * 36 + 32)] }, corrected)
    }
}
