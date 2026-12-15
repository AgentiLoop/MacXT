import Foundation
import Testing
import EmulatorMedia

private func withWriteCacheImage(_ body: (URL, Data) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bytes = Data((0..<(66 * 65536 + 37)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 8) ^ ($0 >> 16)) })
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url, bytes)
}

@Test func ssdWriteCachePreservesResidentPagesAndSnapshots() throws {
    try withWriteCacheImage { url, original in
        let disk = try Media(url: url, writable: true, backend: .solidState)
        var expected = original
        let saved = try #require(disk.read(0..<65536))
        // Resident, absent, spanning, full-page and short final-page writes.
        for (offset, count) in [(17, 512), (65536 - 3, 19), (3 * 65536, 65536),
                                (2 * 65536 + 11, 2 * 65536 + 7), (original.count - 37, 37)] {
            let patch = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 13 + offset) }
            #expect(disk.write(patch, at: offset))
            expected.replaceSubrange(offset..<offset + count, with: patch)
            let range = max(0, offset - 19)..<min(original.count, offset + count + 23)
            #expect(disk.read(range) == expected.subdata(in: range))
            #expect(saved == original.prefix(65536))
        }
        // Fill, evict, and revisit after repeated writes to already-cached pages.
        for page in 0..<66 {
            let offset = page * 65536
            #expect(disk.read(offset..<offset + 512) == expected.subdata(in: offset..<offset + 512))
            #expect(disk.write([0xA5, UInt8(page)], at: offset + 7))
            expected.replaceSubrange(offset + 7..<offset + 9, with: [0xA5, UInt8(page)])
        }
        #expect(disk.write([], at: original.count))
        #expect(!disk.write([1, 2], at: original.count - 1))
        #expect(disk.read(0..<original.count) == expected)
        #expect(try Data(contentsOf: url) == expected)
        #expect(saved == original.prefix(65536))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SSD_WRITE_CACHE_BENCH"] == "1"))
func ssdWriteCacheBenchmark() throws {
    try withWriteCacheImage { url, original in
        let disk = try Media(url: url, writable: true, backend: .solidState)
        let rounds = 2048
        for size in [512, 4096, 65536] {
            let patch = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13 + 7) }
            let expected = UInt64(rounds) * (UInt64(patch[0]) + UInt64(patch[size - 1]))
            for sample in -1..<7 {
                _ = try #require(disk.read(0..<(64 * 65536)))
                var checksum: UInt64 = 0
                let start = ProcessInfo.processInfo.systemUptime
                for i in 0..<rounds {
                    let offset = (i % 64) * 65536
                    #expect(disk.write(patch, at: offset))
                    let data = try #require(disk.read(offset..<offset + size))
                    checksum += UInt64(data[0]) + UInt64(data[size - 1])
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                #expect(checksum == expected)
                if sample >= 0 {
                    print("SSD WRITE CACHE size \(size) sample \(sample) seconds \(elapsed) checksum \(checksum)")
                }
            }
            #expect(disk.read(original.count - 37..<original.count) == original.suffix(37))
        }
    }
}

@Test func ssdFullPageReplacementPreservesSnapshotsAndShortTail() throws {
    try withWriteCacheImage { url, original in
        let disk = try Media(url: url, writable: true, backend: .solidState)
        var expected = original
        for range in [0..<65536, 65536..<196608, 66 * 65536..<original.count] {
            let saved = try #require(disk.read(range))
            for value: UInt8 in [0x5A, 0xA5] {
                let patch = [UInt8](repeating: value, count: range.count)
                #expect(disk.write(patch, at: range.lowerBound))
                expected.replaceSubrange(range, with: patch)
                #expect(disk.read(range) == Data(patch))
                #expect(saved == original.subdata(in: range))
            }
        }
        #expect(disk.read(0..<original.count) == expected)
        #expect(try Data(contentsOf: url) == expected)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SSD_WRITE_ONLY_BENCH"] == "1"))
func ssdWriteOnlyBenchmark() throws {
    try withWriteCacheImage { url, original in
        let pageSize = 65536
        for mode in ["absent", "resident", "snapshots"] {
            for size in [512, 4096, pageSize] {
                for sample in -1..<7 {
                    try original.write(to: url)
                    let disk = try Media(url: url, writable: true, backend: .solidState)
                    var expected = original
                    if mode != "absent" {
                        _ = try #require(disk.read(0..<(64 * pageSize)))
                    }
                    var elapsed = 0.0
                    var snapshotElapsed = 0.0
                    var succeeded = true
                    for batch in 0..<32 {
                        let patch = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13 + batch + 7) }
                        var snapshots: [Data] = []
                        if mode == "snapshots" {
                            let snapshotStart = ProcessInfo.processInfo.systemUptime
                            for page in 0..<64 {
                                snapshots.append(try #require(disk.read(page * pageSize..<(page + 1) * pageSize)))
                            }
                            snapshotElapsed += ProcessInfo.processInfo.systemUptime - snapshotStart
                        }
                        let start = ProcessInfo.processInfo.systemUptime
                        for page in 0..<64 {
                            succeeded = disk.write(patch, at: page * pageSize) && succeeded
                        }
                        elapsed += ProcessInfo.processInfo.systemUptime - start
                        for (page, snapshot) in snapshots.enumerated() {
                            #expect(snapshot == expected.subdata(in: page * pageSize..<(page + 1) * pageSize))
                        }
                        for page in 0..<64 {
                            expected.replaceSubrange(page * pageSize..<page * pageSize + size, with: patch)
                        }
                    }
                    #expect(succeeded)
                    #expect(try Data(contentsOf: url) == expected)
                    #expect(disk.read(0..<original.count) == expected)
                    if sample >= 0 {
                        print("SSD WRITE ONLY mode \(mode) size \(size) sample \(sample) seconds \(elapsed) snapshotSeconds \(snapshotElapsed) combinedSeconds \(elapsed + snapshotElapsed)")
                    }
                    withExtendedLifetime(disk) {}
                }
            }
        }
    }
}
