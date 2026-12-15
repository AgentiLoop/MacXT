import Testing
import OpticalECC
import Foundation

@Test func reedSolomonEncodesAndCorrects() {
    var codeword = [UInt8](repeating: 0, count: 36)
    codeword[31] = 1
    ReedSolomon.encode(&codeword, offset: 0, step: 1)
    #expect(Array(codeword[32..<36]) == [0x0F, 0x36, 0x78, 0x40])
    var sector = (0..<1296).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    let data = Array(sector[0..<1024])
    ReedSolomon.encodeSector(&sector)
    var damaged = sector
    damaged[5] ^= 0x55; damaged[40] ^= 0x01; damaged[700] ^= 0xFF; damaged[701] ^= 0x10
    #expect(ReedSolomon.decodeSector(&damaged) == 4)
    #expect(Array(damaged[0..<1024]) == data)
    var clean = sector
    #expect(ReedSolomon.decodeSector(&clean) == 0)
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
    var sector = (0..<1296).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
    ReedSolomon.encodeSector(&sector)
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

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ECC_BENCHMARK"] == "1"))
func reedSolomonBenchmark() {
    var sector = (0..<1296).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    var checksum = 0
    var start = ProcessInfo.processInfo.systemUptime
    for n in 0..<5_000 {
        sector[n % 1024] &+= 1
        ReedSolomon.encodeSector(&sector)
        checksum &+= Int(sector[1295])
    }
    let encode = ProcessInfo.processInfo.systemUptime - start
    start = ProcessInfo.processInfo.systemUptime
    for _ in 0..<5_000 {
        var copy = sector
        checksum &+= ReedSolomon.decodeSector(&copy) ?? -1
    }
    let clean = ProcessInfo.processInfo.systemUptime - start
    start = ProcessInfo.processInfo.systemUptime
    for n in 0..<5_000 {
        var copy = sector
        copy[n % 1296] ^= 0x5A; copy[(n * 7 + 100) % 1296] ^= 0x11
        checksum &+= ReedSolomon.decodeSector(&copy) ?? -1
        checksum &+= Int(copy[0])
    }
    let damaged = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "ECC BENCH encode %.6f s, clean decode %.6f s, damaged decode %.6f s, checksum %d",
                 encode, clean, damaged, checksum))
}
