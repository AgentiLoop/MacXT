// Clean-room Reed–Solomon (36,32) code over GF(2^8) for the NeXT optical drive,
// written from CLEANROOM_SPEC.md only.

/// An element of GF(2^8) under the field polynomial $11D.
private struct GF: Equatable {
    var bits: UInt8

    static let zero = GF(bits: 0)

    /// α^i for i in 0..<255, and the matching logarithms (log 0 kept as 0).
    private static let tables: (exp: [UInt8], log: [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 255)
        var log = [UInt8](repeating: 0, count: 256)
        var x: UInt16 = 1
        for i in 0..<255 {
            exp[i] = UInt8(x)
            log[Int(x)] = UInt8(i)
            x <<= 1
            if x & 0x100 != 0 { x ^= 0x11D }
        }
        return (exp, log)
    }()

    /// α^e, with e taken modulo 255.
    static func alpha(_ e: Int) -> GF {
        let m = ((e % 255) + 255) % 255
        return GF(bits: tables.exp[m])
    }

    var log: Int { Int(Self.tables.log[Int(bits)]) }

    static func + (a: GF, b: GF) -> GF { GF(bits: a.bits ^ b.bits) }
    static func += (a: inout GF, b: GF) { a = a + b }

    static func * (a: GF, b: GF) -> GF {
        a == .zero || b == .zero ? .zero : alpha(a.log + b.log)
    }

    /// Division by zero is deliberately unguarded: a / 0 yields a.
    static func / (a: GF, b: GF) -> GF {
        a == .zero ? .zero : alpha(a.log - b.log)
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
    /// Generator (x+1)(x+α)(x+α²)(x+α³) without its leading x^4 term.
    private static let generator: [GF] = [0x0F, 0x36, 0x78, 0x40].map { GF(bits: $0) }

    private static let side = Window.length            // 36 × 36 block
    private static let dataRows = Window.dataLength    // 32 data rows / columns

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        (GF(bits: a) * GF(bits: b)).bits
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        (GF(bits: a) / GF(bits: b)).bits
    }

    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int) {
        let w = Window(offset: offset, step: step)
        var remainder = [GF](repeating: .zero, count: generator.count)
        for k in 0..<Window.dataLength {
            let feedback = GF(bits: sector[w.index(k)]) + remainder[0]
            remainder.removeFirst()
            remainder.append(.zero)
            for t in remainder.indices { remainder[t] += feedback * generator[t] }
        }
        for (t, r) in remainder.enumerated() { sector[w.index(Window.dataLength + t)] = r.bits }
    }

    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int? {
        let w = Window(offset: offset, step: step)
        let s = (0..<4).map { j in
            (0..<Window.length).reduce(GF.zero) { sum, power in
                sum + GF(bits: sector[w.index(power: power)]) * GF.alpha(j * power)
            }
        }
        if s.allSatisfy({ $0 == .zero }) { return 0 }

        // Each fix is (power of x, error value).
        let fixes: [(Int, GF)]
        let d = s[0] * s[2] + s[1] * s[1]
        if d == .zero {
            guard s[0] != .zero, s[1] != .zero else { return nil }
            let x = s[1] / s[0]
            guard s[2] / s[1] == x, s[3] / s[2] == x, x.log < Window.length else { return nil }
            fixes = [(x.log, s[0])]
        } else {
            let l1 = (s[0] * s[3] + s[1] * s[2]) / d
            let l2 = (s[1] * s[3] + s[2] * s[2]) / d
            let roots = (0..<Window.length).filter { e in
                let x = GF.alpha(e)
                return x * x + l1 * x + l2 == .zero
            }
            guard roots.count == 2 else { return nil }
            let x1 = GF.alpha(roots[0]), x2 = GF.alpha(roots[1])
            let y1 = (s[1] + s[0] * x2) / (x1 + x2)
            fixes = [(roots[0], y1), (roots[1], s[0] + y1)]
        }
        for (power, value) in fixes { sector[w.index(power: power)] ^= value.bits }
        return fixes.count
    }

    public static func encodeSector(_ sector: inout [UInt8]) {
        for row in stride(from: dataRows - 1, through: 1, by: -1) {
            moveRow(&sector, from: row * dataRows, to: row * side)
        }
        for column in 0..<dataRows { encode(&sector, offset: column, step: side) }
        for row in 0..<side { encode(&sector, offset: row * side, step: 1) }
    }

    public static func decodeSector(_ sector: inout [UInt8]) -> Int? {
        var total = (0..<side).reduce(0) { $0 + (decode(&sector, offset: $1 * side, step: 1) ?? 0) }
        for column in 0..<dataRows {
            guard let fixed = decode(&sector, offset: column, step: side) else { return nil }
            total += fixed
        }
        for row in 1..<dataRows { moveRow(&sector, from: row * side, to: row * dataRows) }
        return total
    }

    private static func moveRow(_ sector: inout [UInt8], from: Int, to: Int) {
        sector.replaceSubrange(to..<to + dataRows, with: sector[from..<from + dataRows])
    }
}
