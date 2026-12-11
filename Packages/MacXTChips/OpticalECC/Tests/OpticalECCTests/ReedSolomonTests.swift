import Testing
import OpticalECC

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
