// Clean-room Reed–Solomon (36,32) code over GF(2^8) for the NeXT optical drive,
// written from CLEANROOM_SPEC.md only.

/// GF(2^8) under the field polynomial $11D, on plain bytes. The power table runs to 512
/// entries (α^i for i mod 255) so that a sum or a shifted difference of two logarithms
/// indexes it directly, without a modulo.
private enum Field {
    static let (exp, log): ([UInt8], [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 512)
        var log = [UInt8](repeating: 0, count: 256)      // log 0 kept as 0
        var x: UInt16 = 1
        for i in 0..<255 {
            exp[i] = UInt8(x)
            log[Int(x)] = UInt8(i)
            x <<= 1
            if x & 0x100 != 0 { x ^= 0x11D }
        }
        for i in 255..<512 { exp[i] = exp[i - 255] }
        return (exp, log)
    }()

    @inline(__always) static func log(_ a: UInt8) -> Int { Int(log[Int(a)]) }

    @inline(__always) static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : exp[log(a) + log(b)]
    }

    /// Division by zero is deliberately unguarded: a / 0 yields a.
    @inline(__always) static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 ? 0 : exp[log(a) - log(b) + 255]
    }
}

/// A 36-byte codeword seen through a strided window of a larger buffer.
/// Index k is the coefficient of x^(35−k).
private struct Window {
    static let length = 36
    static let dataLength = 32
    let offset: Int
    let step: Int

    func index(_ k: Int) -> Int { offset + k * step }

    /// The codeword byte holding the coefficient of x^power.
    func index(power: Int) -> Int { index(Self.length - 1 - power) }
}

public enum ReedSolomon {
    /// Logarithms of the generator (x+1)(x+α)(x+α²)(x+α³) without its leading x^4 term,
    /// whose coefficients are $0F, $36, $78, $40 (none zero).
    private static let generatorLogs: (Int, Int, Int, Int) =
        (Field.log(0x0F), Field.log(0x36), Field.log(0x78), Field.log(0x40))

    private static let side = Window.length            // 36 × 36 block
    private static let dataRows = Window.dataLength    // 32 data rows / columns

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 { Field.multiply(a, b) }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 { Field.divide(a, b) }

    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        let w = Window(offset: offset, step: step)
        let exp = Field.exp
        let g = generatorLogs
        // The four remainder bytes, highest power first, shifted through as each data byte arrives.
        precondition(offset >= 0 && step >= 0 && w.index(Window.length - 1) < sector.count)
        var (r0, r1, r2, r3): (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
        sector.withUnsafeBufferPointer { bytes in
            exp.withUnsafeBufferPointer { exp in
                Field.log.withUnsafeBufferPointer { log in
                    for k in 0..<Window.dataLength {
                        let feedback = bytes[w.index(k)] ^ r0
                        if feedback == 0 {
                            (r0, r1, r2, r3) = (r1, r2, r3, 0)
                        } else {
                            let f = Int(log[Int(feedback)])
                            (r0, r1, r2, r3) = (r1 ^ exp[f + g.0], r2 ^ exp[f + g.1], r3 ^ exp[f + g.2], exp[f + g.3])
                        }
                    }
                }
            }
        }
        sector[w.index(32)] = r0
        sector[w.index(33)] = r1
        sector[w.index(34)] = r2
        sector[w.index(35)] = r3
    }

    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        let w = Window(offset: offset, step: step)
        let exp = Field.exp
        // Syndromes s_j = c(α^j), by Horner's rule from the highest power down.
        precondition(offset >= 0 && step >= 0 && w.index(Window.length - 1) < sector.count)
        var (s0, s1, s2, s3): (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
        // The window was checked above and the tables hold every index used, so the
        // per-byte reads skip their bounds checks.
        sector.withUnsafeBufferPointer { bytes in
            exp.withUnsafeBufferPointer { exp in
                Field.log.withUnsafeBufferPointer { log in
                    for k in 0..<Window.length {
                        let c = bytes[w.index(k)]
                        s0 ^= c
                        s1 = (s1 == 0 ? 0 : exp[Int(log[Int(s1)]) + 1]) ^ c
                        s2 = (s2 == 0 ? 0 : exp[Int(log[Int(s2)]) + 2]) ^ c
                        s3 = (s3 == 0 ? 0 : exp[Int(log[Int(s3)]) + 3]) ^ c
                    }
                }
            }
        }
        if s0 | s1 | s2 | s3 == 0 { return 0 }

        let mul = Field.multiply, div = Field.divide
        let d = mul(s0, s2) ^ mul(s1, s1)
        if d == 0 {
            guard s0 != 0, s1 != 0 else { return nil }
            let x = div(s1, s0)
            guard div(s2, s1) == x, div(s3, s2) == x, Field.log(x) < Window.length else { return nil }
            sector[w.index(power: Field.log(x))] ^= s0
            return 1
        }
        let l1 = div(mul(s0, s3) ^ mul(s1, s2), d)
        let l2 = div(mul(s1, s3) ^ mul(s2, s2), d)
        var roots = (-1, -1)
        var found = 0
        for e in 0..<Window.length {
            let x = exp[e]
            guard mul(x, x) ^ mul(l1, x) ^ l2 == 0 else { continue }
            found += 1
            if found == 1 { roots.0 = e } else if found == 2 { roots.1 = e } else { return nil }
        }
        guard found == 2 else { return nil }
        let x1 = exp[roots.0], x2 = exp[roots.1]
        let y1 = div(s1 ^ mul(s0, x2), x1 ^ x2)
        sector[w.index(power: roots.0)] ^= y1
        sector[w.index(power: roots.1)] ^= s0 ^ y1
        return 2
    }

    public static func encodeSector(_ sector: inout [UInt8]) {
        for row in stride(from: dataRows - 1, through: 1, by: -1) {
            moveRow(&sector, from: row * dataRows, to: row * side)
        }
        for column in 0..<dataRows { encode(&sector, offset: column, step: side) }
        for row in 0..<side { encode(&sector, offset: row * side, step: 1) }
    }

    public static func decodeSector(_ sector: inout [UInt8]) -> Int? {
        var total = 0
        for row in 0..<side { total += decode(&sector, offset: row * side, step: 1) ?? 0 }
        for column in 0..<dataRows {
            guard let fixed = decode(&sector, offset: column, step: side) else { return nil }
            total += fixed
        }
        for row in 1..<dataRows { moveRow(&sector, from: row * side, to: row * dataRows) }
        return total
    }

    /// Moves one 32-byte row inside the sector; the two places may overlap.
    private static func moveRow(_ sector: inout [UInt8], from: Int, to: Int) {
        precondition(from >= 0 && to >= 0 && max(from, to) + dataRows <= sector.count)
        sector.withUnsafeMutableBytes { bytes in
            (bytes.baseAddress! + to).copyMemory(from: bytes.baseAddress! + from, byteCount: dataRows)
        }
    }
}
