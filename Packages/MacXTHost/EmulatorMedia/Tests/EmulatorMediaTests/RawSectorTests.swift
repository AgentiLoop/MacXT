import Foundation
import Testing
@testable import EmulatorMedia

private func rawDisc(_ sectors: Int) -> (raw: Data, payload: Data) {
    var raw = Data(), payload = Data()
    for sector in 0..<sectors {
        let bytes = Data((0..<2048).map { UInt8(truncatingIfNeeded: sector * 37 + $0 * 13) })
        raw.append(contentsOf: [0] + Array(repeating: UInt8(255), count: 10) + [0, 7, 8, 9, 1])
        raw.append(bytes)
        raw.append(Data(repeating: 0xA5, count: 288))
        payload.append(bytes)
    }
    return (raw, payload)
}

@Test func rawSectorExtractionMatchesEveryStartingByte() throws {
    let disc = rawDisc(4)
    for skip in 0..<2048 {
        for count in [1, 17, 2048, 4097, 8192 - skip] {
            let sectors = (skip + count + 2047) / 2048
            let raw = Data(disc.raw.prefix(sectors * 2352))
            let expected = disc.payload.subdata(in: skip..<skip + count)
            #expect(RawSector.userData(in: raw, skip: skip, count: count) == expected)
        }
    }
    #expect(RawSector.userData(in: Data(), skip: 0, count: 0) == Data())
    // Foundation slices may retain nonzero indices.
    var prefixed = Data(repeating: 42, count: 23)
    prefixed.append(disc.raw)
    let slice = prefixed[23...]
    #expect(slice.startIndex == 23)
    #expect(RawSector.userData(in: slice, skip: 2047, count: 4098) == disc.payload.subdata(in: 2047..<6145))
    let retained = try #require(RawSector.userData(in: disc.raw, skip: 1, count: 8191))
    var changed = disc.raw
    changed[16] ^= 255
    #expect(retained == disc.payload.subdata(in: 1..<8192))
}

@Test func rawSectorExtractionValidatesEveryHeaderAndIgnoresNonPayload() {
    let disc = rawDisc(3)
    for sector in 0..<3 {
        for byte in Array(0..<12) + [15] {
            var invalid = disc.raw
            invalid[sector * 2352 + byte] ^= 255
            #expect(RawSector.userData(in: invalid, skip: 2047, count: 2050) == nil)
        }
        for mode: UInt8 in [0, 2, 255] {
            var invalid = disc.raw
            invalid[sector * 2352 + 15] = mode
            #expect(RawSector.userData(in: invalid, skip: 0, count: 6144) == nil)
        }
    }
    var irrelevant = disc.raw
    for sector in 0..<3 {
        for byte in [12, 13, 14, 2064, 2351] { irrelevant[sector * 2352 + byte] ^= 255 }
    }
    #expect(RawSector.userData(in: irrelevant, skip: 0, count: 6144) == disc.payload)
    #expect(disc.raw[15] == 1)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RAW_SECTOR_BENCHMARK"] == "1"))
func rawSectorExtractionBenchmark() throws {
    for (sectors, skip, count) in [(1, 1023, 1), (1, 0, 2048), (32, 1, 65534)] {
        let disc = rawDisc(sectors)
        let expected = disc.payload.subdata(in: skip..<skip + count)
        var samples: [Double] = []
        for sample in 0..<8 {
            var outputs: [Data] = []
            outputs.reserveCapacity(1024)
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<1024 {
                guard let bytes = RawSector.userData(in: disc.raw, skip: skip, count: count) else {
                    Issue.record("Valid raw sectors rejected")
                    return
                }
                outputs.append(bytes)
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(outputs.count == 1024)
            #expect(outputs.allSatisfy { $0 == expected })
            if sample > 0 { samples.append(elapsed) }
        }
        print("RAW SECTOR count=\(count) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
