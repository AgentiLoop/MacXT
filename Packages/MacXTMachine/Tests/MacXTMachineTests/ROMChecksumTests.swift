import Foundation
import Testing
import zlib
@testable import MacXTMachine

private func romCRC(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
    let value = UInt32(bytes.withUnsafeBytes {
        crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count))
    })
    return [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
}

private func checksumROM(seed: UInt64, gray: Bool) -> [UInt8] {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    var state = seed
    for index in 0x800..<0x1E000 {
        state = state &* 6364136223846793005 &+ 1
        rom[index] = UInt8(truncatingIfNeeded: state >> 32)
    }
    let function: [UInt8] = [
        0x74, gray ? 16 : 2, 0x21, 0x42, 0x03, 0x24,
        0x21, 0x7C, 0, 0, 0x04, 0x60, 0x03, 0x2C,
        0x11, 0x68, 0, 0x09, 0x03, 0x4C, 0x4E, 0x75,
    ]
    rom.replaceSubrange(0x400..<0x400 + function.count, with: function)
    rom.replaceSubrange(26..<30, with: romCRC(rom[30...]))
    return rom
}

@Test func screenROMChecksumMatchesIndependentCRC() throws {
    #expect(romCRC(Array("123456789".utf8)[...]) == [0xCB, 0xF4, 0x39, 0x26])
    for seed: UInt64 in [0, 1, 0x1234_5678] {
        for gray in [false, true] {
            for turbo in [false, true] {
                let original = checksumROM(seed: seed, gray: gray)
                let patched = try NeXTBus.describingScreen(.hd, rom: original, turbo: turbo, color: !gray)
                #expect(patched.count == original.count)
                #expect(Array(patched[26..<30]) == romCRC(patched[30...]))
                #expect(patched[26..<30] != original[26..<30])
                #expect(Array(patched[0x40E..<0x414]) == [0x4E, 0xF9, 0x01, 0x01, 0xF0, 0])
                // The stamp, hook and trampoline are the only changed ranges in this fixture.
                #expect(patched[..<26] == original[..<26])
                #expect(patched[30..<0x40E] == original[30..<0x40E])
                #expect(patched[0x414..<0x1F000] == original[0x414..<0x1F000])
                #expect(patched[0x1F048...] == original[0x1F048...])
                #expect(Array(original[26..<30]) == romCRC(original[30...]))

                var invalid = original
                invalid[26] ^= 0x80
                let untouchedStamp = invalid[26..<30]
                let invalidPatched = try NeXTBus.describingScreen(.hd, rom: invalid, turbo: turbo, color: !gray)
                #expect(invalidPatched[26..<30] == untouchedStamp)
                #expect(invalidPatched[30...] == patched[30...])
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ROM_BENCHMARK"] == "1"))
func screenROMPreparationBenchmark() throws {
    let original = checksumROM(seed: 0x1234_5678, gray: false)
    let expected = try NeXTBus.describingScreen(.hd, rom: original, turbo: true, color: true)
    #expect(Array(expected[26..<30]) == romCRC(expected[30...]))
    var samples: [Double] = []
    var checksum: UInt64 = 0
    for _ in 0..<7 {
        let start = DispatchTime.now().uptimeNanoseconds
        var last: [UInt8] = []
        for _ in 0..<50 {
            last = try NeXTBus.describingScreen(.hd, rom: original, turbo: true, color: true)
            checksum &+= last[26..<30].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        #expect(last == expected)
    }
    #expect(checksum == 1_286_256_431_600)
    print("ROM preparations=50 samples_ms=\(samples) median_ms=\(samples.sorted()[3]) checksum=\(checksum)")
}
