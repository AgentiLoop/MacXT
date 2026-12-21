import Testing
import OpticalECC
import Foundation

@Test func reedSolomonEncodesAndCorrects() {
    var codeword = [UInt8](repeating: 0, count: 36)
    codeword[31] = 1
    ReedSolomon.encode(&codeword, offset: 0, step: 1)
    #expect(Array(codeword[32..<36]) == [0x0F, 0x36, 0x78, 0x40])
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    let checked = ReedSolomon.checked(plain)
    #expect(checked.count == 1296)
    // Each row of the block starts a row of 36.
    for row in 0..<32 { #expect(Array(checked[(row * 36)..<(row * 36 + 32)]) == Array(plain[(row * 32)..<(row * 32 + 32)])) }
    var damaged = checked
    damaged[5] ^= 0x55; damaged[40] ^= 0x01; damaged[700] ^= 0xFF; damaged[701] ^= 0x10
    let mended = ReedSolomon.plain(fromChecked: damaged)
    #expect(mended.corrected == 4 && mended.block == plain)
    let clean = ReedSolomon.plain(fromChecked: checked)
    #expect(clean.corrected == 0 && clean.block == plain)
}

/// What the NeXTcube's ROM does to a block in its power-on test (Rev 2.5 v66 at $010039AC):
/// eight single bytes, and 32 bytes in a run.
func romDamage(_ block: inout [UInt8]) {
    block[1] = ~block[1]
    block[50] &+= 1
    block[100] = ~block[100] &- 100
    block[200] &-= 1
    block[777] = ~block[777]
    block[890] &+= 23
    block[1111] = block[1110] &+ 39
    block[1290] &+= 22
    for index in 533..<565 {
        let remainder = Int32(bitPattern: ~UInt32(block[index])) % 47
        block[index] = UInt8(truncatingIfNeeded: remainder + 37)
    }
}

/// The ROM fails with code 84 unless the count is 36, and with 86 unless the block comes back.
@Test func reedSolomonMendsTheROMsDamageAndCountsThirtySix() {
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0) }
    var damaged = ReedSolomon.checked(plain)
    romDamage(&damaged)
    let mended = ReedSolomon.plain(fromChecked: damaged)
    #expect(mended.corrected == 36)
    #expect(mended.block == plain)
}

/// A row or column that cannot be mended is left, and the rest is still mended.
@Test func reedSolomonLeavesWhatItCannotMend() {
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 9) }
    var damaged = ReedSolomon.checked(plain)
    for index in [0, 1, 2, 36, 37, 38, 72, 73, 74] { damaged[index] ^= 0x81 } // three in each of three rows and columns
    damaged[36 * 20 + 7] ^= 0x10
    let result = ReedSolomon.plain(fromChecked: damaged)
    #expect(result.block != plain)
    #expect(Array(result.block[(32 * 3)...]) == Array(plain[(32 * 3)...]))
}

@Test func reedSolomonFieldMatchesSchoolbookArithmetic() {
    // Carry-less multiply reduced by $11D, independent of the tables.
    func slow(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var p: UInt16 = 0, x = UInt16(a)
        for bit in 0..<8 where b >> bit & 1 == 1 { p ^= x << bit }
        for bit in stride(from: 15, through: 8, by: -1) where p >> bit & 1 == 1 { p ^= 0x11D << (bit - 8) }
        return UInt8(p)
    }
    for a in 0...255 {
        for b in 0...255 {
            let (x, y) = (UInt8(a), UInt8(b))
            #expect(ReedSolomon.multiply(x, y) == slow(x, y))
            if b != 0 { #expect(ReedSolomon.multiply(ReedSolomon.divide(x, y), y) == x) }
        }
        #expect(ReedSolomon.divide(UInt8(a), 0) == UInt8(a))   // division by zero yields a
    }
}

@Test func reedSolomonCorrectsEveryPairInARow() {
    let sector = ReedSolomon.checked((0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) })
    for i in 0..<36 {
        for j in i..<36 {
            var damaged = sector
            damaged[36 * 3 + i] ^= 0xA5
            if j != i { damaged[36 * 3 + j] ^= 0x3C }
            #expect(ReedSolomon.decode(&damaged, offset: 36 * 3, step: 1) == (i == j ? 1 : 2))
            #expect(damaged == sector)
        }
    }
    var three = sector
    three[0] ^= 1; three[1] ^= 2; three[2] ^= 3
    #expect(ReedSolomon.decode(&three, offset: 0, step: 1) == nil || three != sector)
}

@Test func reedSolomonStridedCodewordEquations() {
    // Evaluate the documented roots using polynomial-basis arithmetic, not production tables.
    func product(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var result: UInt16 = 0
        for bit in 0..<8 where b & (1 << bit) != 0 { result ^= UInt16(a) << bit }
        for bit in stride(from: 14, through: 8, by: -1) where result & (1 << bit) != 0 {
            result ^= UInt16(0x11D) << (bit - 8)
        }
        return UInt8(result)
    }
    let offset = 7, step = 3
    var bytes = [UInt8](repeating: 0xA7, count: 120)
    for i in 0..<32 { bytes[offset + i * step] = UInt8(truncatingIfNeeded: i * 19 + 11) }
    let before = bytes
    ReedSolomon.encode(&bytes, offset: offset, step: step)
    for i in bytes.indices {
        if !(32..<36).contains((i - offset) / step) || (i - offset) % step != 0 {
            #expect(bytes[i] == before[i])
        }
    }
    for root: UInt8 in [1, 2, 4, 8] {
        let remainder = (0..<36).reduce(UInt8(0)) { product($0, root) ^ bytes[offset + $1 * step] }
        #expect(remainder == 0)
    }
    let encoded = bytes
    for first in 0..<35 {
        for second in (first + 1)..<36 {
            var damaged = encoded
            // Equal magnitudes exercise a zero first residual with two errors.
            damaged[offset + first * step] ^= 0xD3
            damaged[offset + second * step] ^= 0xD3
            #expect(ReedSolomon.decode(&damaged, offset: offset, step: step) == 2)
            #expect(damaged == encoded)
        }
    }
    var rejected = encoded
    rejected[offset] ^= 1
    rejected[offset + step] ^= 2
    rejected[offset + 2 * step] ^= 3
    let damaged = rejected
    #expect(ReedSolomon.decode(&rejected, offset: offset, step: step) == nil)
    #expect(rejected == damaged)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ECC_BENCHMARK"] == "1"))
func reedSolomonBenchmark() {
    var plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    var checked: [UInt8] = []
    var checksum = 0
    var start = ProcessInfo.processInfo.systemUptime
    for n in 0..<5_000 {
        plain[n % 1024] &+= 1
        checked = ReedSolomon.checked(plain)
        checksum &+= Int(checked[1295])
    }
    let encode = ProcessInfo.processInfo.systemUptime - start
    start = ProcessInfo.processInfo.systemUptime
    for _ in 0..<5_000 { checksum &+= ReedSolomon.plain(fromChecked: checked).corrected }
    let clean = ProcessInfo.processInfo.systemUptime - start
    start = ProcessInfo.processInfo.systemUptime
    for n in 0..<5_000 {
        var copy = checked
        copy[n % 1296] ^= 0x5A; copy[(n * 7 + 100) % 1296] ^= 0x11
        let result = ReedSolomon.plain(fromChecked: copy)
        checksum &+= result.corrected &+ Int(result.block[0])
    }
    let damaged = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "ECC BENCH encode %.6f s, clean decode %.6f s, damaged decode %.6f s, checksum %d",
                 encode, clean, damaged, checksum))
}
