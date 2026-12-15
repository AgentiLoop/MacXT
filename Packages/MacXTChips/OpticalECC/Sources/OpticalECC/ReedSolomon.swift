// Reed-Solomon (36,32) code over GF(2^8) used by the NeXT magneto-optical drive,
// written from CLEANROOM_SPEC.md. A sector is a 36 x 36 block: 32 x 32 data bytes,
// each row and each data column carrying four check bytes.

public enum ReedSolomon {
    // Powers of alpha (field polynomial $11D), repeated so that any sum of two logs,
    // or a difference plus 255, indexes the table without a modulo.
    private static let antilog: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 512)
        var value = 1
        for i in 0..<255 {
            table[i] = UInt8(value)
            table[i + 255] = UInt8(value)
            value <<= 1
            if value > 0xFF { value ^= 0x11D }
        }
        table[510] = table[0]
        table[511] = table[1]
        return table
    }()

    // log[0] is 0, which makes a / 0 come out as a.
    private static let logTable: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for i in 0..<255 { table[Int(antilog[i])] = i }
        return table
    }()

    /// g(x) = (x+1)(x+α)(x+α²)(x+α³) = x^4 + $0F x^3 + $36 x^2 + $78 x + $40.
    private static let generator: [UInt8] = [0x0F, 0x36, 0x78, 0x40]

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        if a == 0 || b == 0 { return 0 }
        return antilog[logTable[Int(a)] + logTable[Int(b)]]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        if a == 0 { return 0 }
        return antilog[logTable[Int(a)] - logTable[Int(b)] + 255]
    }

    /// Writes the four check bytes of the codeword at offset + k*step, k = 0...35.
    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        var r0: UInt8 = 0, r1: UInt8 = 0, r2: UInt8 = 0, r3: UInt8 = 0
        for k in 0..<32 {
            let f = sector[offset + k * step] ^ r0
            r0 = r1 ^ multiply(f, generator[0])
            r1 = r2 ^ multiply(f, generator[1])
            r2 = r3 ^ multiply(f, generator[2])
            r3 = multiply(f, generator[3])
        }
        sector[offset + 32 * step] = r0
        sector[offset + 33 * step] = r1
        sector[offset + 34 * step] = r2
        sector[offset + 35 * step] = r3
    }

    /// Corrects up to two bad bytes. Returns how many were corrected, or nil if the
    /// codeword cannot be corrected (it is then left as it was).
    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        // Syndromes S_j = c(α^j), evaluated by Horner's rule from byte 0 (x^35) down.
        var s0: UInt8 = 0, s1: UInt8 = 0, s2: UInt8 = 0, s3: UInt8 = 0
        for k in 0..<36 {
            let byte = sector[offset + k * step]
            s0 ^= byte
            s1 = multiply(s1, 2) ^ byte
            s2 = multiply(s2, 4) ^ byte
            s3 = multiply(s3, 8) ^ byte
        }
        if s0 | s1 | s2 | s3 == 0 { return 0 }
        let s = [s0, s1, s2, s3]

        // Byte holding the coefficient of x^e.
        func position(_ e: Int) -> Int { offset + (35 - e) * step }

        let d = multiply(s[0], s[2]) ^ multiply(s[1], s[1])
        if d == 0 {
            if s[0] == 0 || s[1] == 0 { return nil }
            let x = divide(s[1], s[0])
            if divide(s[2], s[1]) != x || divide(s[3], s[2]) != x { return nil }
            let e = logTable[Int(x)]
            if e >= 36 { return nil }
            sector[position(e)] ^= s[0]
            return 1
        }

        let l1 = divide(multiply(s[0], s[3]) ^ multiply(s[1], s[2]), d)
        let l2 = divide(multiply(s[1], s[3]) ^ multiply(s[2], s[2]), d)
        var roots: [Int] = []
        for e in 0..<36 {
            let x = antilog[e]
            if multiply(x, x) ^ multiply(l1, x) ^ l2 == 0 { roots.append(e) }
        }
        if roots.count != 2 { return nil }
        let x1 = antilog[roots[0]], x2 = antilog[roots[1]]
        let y1 = divide(s[1] ^ multiply(s[0], x2), x1 ^ x2)
        sector[position(roots[0])] ^= y1
        sector[position(roots[1])] ^= s[0] ^ y1
        return 2
    }

    /// Turns 1024 data bytes at the front of `sector` into an encoded 36 x 36 block.
    public static func encodeSector(_ sector: inout [UInt8]) {
        // Rows move up the buffer and overlap their old place, so copy from the end.
        for row in (1...31).reversed() {
            for i in (0..<32).reversed() { sector[row * 36 + i] = sector[row * 32 + i] }
        }
        for column in 0..<32 { encode(&sector, offset: column, step: 36) }
        for row in 0..<36 { encode(&sector, offset: row * 36, step: 1) }
    }

    /// Corrects a 36 x 36 block and packs its 1024 data bytes at the front.
    /// Returns the number of bytes corrected, or nil if a column cannot be corrected.
    public static func decodeSector(_ sector: inout [UInt8]) -> Int? {
        var corrected = 0
        for row in 0..<36 {
            corrected += decode(&sector, offset: row * 36, step: 1) ?? 0
        }
        for column in 0..<32 {
            guard let count = decode(&sector, offset: column, step: 36) else { return nil }
            corrected += count
        }
        for row in 1...31 {
            for i in 0..<32 { sector[row * 32 + i] = sector[row * 36 + i] }
        }
        return corrected
    }
}
