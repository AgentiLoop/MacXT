import Foundation
import Testing
import EmulatorMedia

private func spanningImage(_ body: (URL, Data) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bytes = Data((0..<(5 * 1024 * 1024 + 37)).map { UInt8(truncatingIfNeeded: $0 &* 17 ^ ($0 >> 12)) })
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url, bytes)
}

@Test func ssdSpanningReadsPreserveBytesAndSnapshots() throws {
    try spanningImage { url, original in
        let disk = try Media(url: url, writable: true, backend: .solidState)
        let page = 65536
        for range in [page - 1..<page + 1, 17..<page * 3 + 19,
                      page * 63 - 13..<page * 65 + 23, 0..<original.count,
                      original.count - page - 7..<original.count] {
            let saved = try #require(disk.read(range))
            #expect(saved.startIndex == 0)
            #expect(saved == original.subdata(in: range))
            var changed = saved
            changed[0] ^= 0xFF
            #expect(disk.read(range) == saved)
            #expect(changed[0] == saved[0] ^ 0xFF)
        }
        let range = page - 3..<page * 3 + 7
        let saved = try #require(disk.read(range))
        let patch = [UInt8](repeating: 0x5A, count: page + 11)
        #expect(disk.write(patch, at: page - 1))
        var expected = original
        expected.replaceSubrange(page - 1..<page - 1 + patch.count, with: patch)
        #expect(disk.read(range) == expected.subdata(in: range))
        #expect(saved == original.subdata(in: range))
    }
}

@Test func ssdSpanningReadDoesNotReturnPartialDataAfterTruncation() throws {
    try spanningImage { url, _ in
        let disk = try Media(url: url, backend: .solidState)
        #expect(disk.read(0..<512)?.count == 512)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: 65536 + 13)
        #expect(disk.read(65530..<131072) == nil)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SSD_SPAN_BENCH"] == "1"))
func ssdSpanningReadBenchmark() throws {
    try spanningImage { url, bytes in
        let disk = try Media(url: url, backend: .solidState)
        _ = try #require(disk.read(0..<(4 * 1024 * 1024)))
        for size in [512, 65536, 262144] {
            let offsets = (0..<1024).map { ($0 * 4093) % (4 * 1024 * 1024 - size) }
            let expected = offsets.reduce(UInt64(0)) { sum, offset in
                sum + UInt64(bytes[offset]) + UInt64(bytes[offset + size - 1])
            }
            for sample in 0..<7 {
                var checksum: UInt64 = 0
                let start = ProcessInfo.processInfo.systemUptime
                for offset in offsets {
                    let data = try #require(disk.read(offset..<offset + size))
                    checksum += UInt64(data[0]) + UInt64(data[size - 1])
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                #expect(checksum == expected)
                print("SSD SPAN size \(size) sample \(sample) seconds \(elapsed) checksum \(checksum)")
            }
        }
    }
}
