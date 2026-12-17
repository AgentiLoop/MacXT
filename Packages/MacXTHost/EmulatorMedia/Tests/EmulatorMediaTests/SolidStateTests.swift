import Foundation
import Testing
@testable import EmulatorMedia

private func withSSDImage(_ body: (URL, Data) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bytes = Data((0..<(5 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 9)) })
    try bytes.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url, bytes)
}

@Test func solidStateReadsMatchImageAcrossPagesAndEviction() throws {
    try withSSDImage { url, bytes in
        let disk = try Media(url: url, backend: .solidState)
        #expect(disk.backend == .solidState && !disk.isWritable)
        for range in [0..<512, 65530..<65550, 0..<bytes.count, bytes.count - 17..<bytes.count, 0..<512] {
            #expect(disk.read(range) == bytes.subdata(in: range))
        }
        #expect(disk.read(-1..<1) == nil)
        #expect(disk.read(bytes.count..<bytes.count + 1) == nil)
        #expect(disk.read(bytes.count..<bytes.count) == Data())
        #expect(!disk.write([1], at: 0))
        #expect(throws: (any Error).self) { try Media(url: url, writable: true) }
    }
}

@Test func solidStateWritesInvalidateCacheAndPersistWithoutClosing() throws {
    try withSSDImage { url, original in
        var expected = original
        do {
            let disk = try Media(url: url, writable: true, backend: .solidState)
            #expect(disk.isWritable)
            #expect(disk.read(0..<131072) == original.prefix(131072))
            let changed = [UInt8](repeating: 0xA5, count: 66000)
            #expect(disk.write(changed, at: 65530))
            expected.replaceSubrange(65530..<65530 + changed.count, with: changed)
            #expect(disk.read(0..<196608) == expected.prefix(196608))
            #expect(try Data(contentsOf: url) == expected)
            #expect(!disk.write([1], at: Int.max))
            #expect(!disk.write([1], at: -1))
            #expect(!disk.write([1, 2], at: original.count - 1))
            #expect(disk.write([], at: original.count))
            #expect(throws: (any Error).self) { try Media(url: url, writable: true, backend: .solidState) }
            #expect(throws: (any Error).self) { try Media(url: url, backend: .solidState) }
        }
        let reopened = try Media(url: url, writable: true)
        #expect(reopened.read(0..<original.count) == expected)
    }
}

@Test func solidStateRejectsEmptyAndDeviceFiles() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(throws: (any Error).self) { try Media(url: url, backend: .solidState) }
    #expect(throws: (any Error).self) { try Media(url: URL(fileURLWithPath: "/dev/null"), backend: .solidState) }
}

@Test func solidStateReadResultsRemainIndependent() throws {
    try withSSDImage { url, original in
        let disk = try Media(url: url, writable: true, backend: .solidState)
        for range in [512..<1024, 65536..<131072, original.count - 17..<original.count] {
            let saved = try #require(disk.read(range))
            #expect(saved.startIndex == 0)
            var changed = saved
            changed[0] ^= 0xFF
            #expect(disk.read(range) == original.subdata(in: range))
            #expect(disk.write([0xA5], at: range.lowerBound))
            #expect(saved == original.subdata(in: range))
            let reread = try #require(disk.read(range))
            #expect(reread[0] == 0xA5)
            #expect(changed[0] == original[range.lowerBound] ^ 0xFF)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SSD_BENCH"] == "1"))
func solidStateBackendBenchmark() throws {
    try withSSDImage { url, bytes in
        for size in [512, 4096, 65536] {
            var times: [Media.Backend: [Double]] = [:]
            for round in 0..<6 {
                let backends: [Media.Backend] = round % 2 == 0 ? [.standard, .solidState] : [.solidState, .standard]
                for backend in backends {
                    let disk = try Media(url: url, backend: backend)
                    var sum = 0
                    let rounds = 16384
                    let start = ProcessInfo.processInfo.systemUptime
                    for i in 0..<rounds {
                        let offset = (i * size) % (4 * 1024 * 1024)
                        let data = try #require(disk.read(offset..<offset + size))
                        sum += Int(data[0])
                    }
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    #expect(sum == (0..<rounds).reduce(0) { $0 + Int(bytes[($1 * size) % (4 * 1024 * 1024)]) })
                    times[backend, default: []].append(elapsed)
                }
            }
            let standard = times[.standard]!.sorted()[3]
            let ssd = times[.solidState]!.sorted()[3]
            print(String(format: "SSD backend %d-byte reads: standard %.1f MiB/s, SSD %.1f MiB/s, %.2fx (6 alternating runs, cache-resident workload; not guest throughput)", size, Double(size * 16384) / 1048576 / standard, Double(size * 16384) / 1048576 / ssd, standard / ssd))
        }
    }
}
