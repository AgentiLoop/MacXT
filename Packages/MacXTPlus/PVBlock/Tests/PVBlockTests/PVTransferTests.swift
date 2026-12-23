import Foundation
import Testing
import PVBlock

private func pvImage(_ body: (URL, [UInt8]) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bytes = (0..<131_072).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ $0 / 512) }
    try Data(bytes).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url, bytes)
}

private func transfer(_ device: PVBlockDevice, _ command: UInt32, lba: UInt32 = 0,
                      offset: UInt32 = 0, count: UInt32 = 512, ram: inout [UInt8]) {
    device.writeRegister(lba, at: 24, ram: &ram, ramBase: 0x0400_0000)
    device.writeRegister(0x0400_0000 + offset, at: 28, ram: &ram, ramBase: 0x0400_0000)
    device.writeRegister(count, at: 32, ram: &ram, ramBase: 0x0400_0000)
    device.writeRegister(command, at: 36, ram: &ram, ramBase: 0x0400_0000)
}

@Test func pvTransfersPreserveSnapshotsAndBoundaries() throws {
    try pvImage { url, initial in
        let device = try PVBlockDevice(url: url)
        var expected = initial
        var ram = (0..<131_089).map { UInt8(truncatingIfNeeded: $0 &* 19) }
        for count: UInt32 in [512, 4096, 65536] {
            let expectedRAM = ram.map { $0 }
            let snapshot = ram
            transfer(device, 2, lba: 3, offset: 17, count: count, ram: &ram)
            #expect(device.status == .ok)
            #expect(device.completed == count)
            #expect(ram == snapshot)
            expected.replaceSubrange(1536..<(1536 + Int(count)), with: snapshot[17..<(17 + Int(count))])
            #expect(try Data(contentsOf: url) == Data(expected))
            transfer(device, 1, lba: 3, offset: 65553, count: count, ram: &ram)
            #expect(device.status == .ok)
            #expect(device.completed == count)
            #expect(Array(ram[65553..<(65553 + Int(count))]) == Array(snapshot[17..<(17 + Int(count))]))
            #expect(Array(ram[..<65553]) == Array(snapshot[..<65553]))
            #expect(Array(ram[(65553 + Int(count))...]) == Array(snapshot[(65553 + Int(count))...]))
            #expect(snapshot == expectedRAM)
        }
        #expect(device.readBytes == 70144)
        #expect(device.writeBytes == 70144)
    }
}

@Test func pvRejectedTransfersLeaveRAMAndDiskUnchanged() throws {
    try pvImage { url, initial in
        let device = try PVBlockDevice(url: url, writable: false)
        var ram = [UInt8](repeating: 91, count: 1024)
        let snapshot = ram
        transfer(device, 2, ram: &ram)
        #expect(device.status == .readOnly)
        for (lba, offset, count): (UInt32, UInt32, UInt32) in [
            (0, 0, 0), (0, 0, 513), (0, 0, 66048), (256, 0, 512),
            (255, 0, 1024), (0, 513, 512), (0, 1025, 512)
        ] {
            transfer(device, 1, lba: lba, offset: offset, count: count, ram: &ram)
            #expect(device.status == .invalidRange)
            #expect(device.completed == 0)
        }
        transfer(device, 9, ram: &ram)
        #expect(device.status == .invalidCommand)
        #expect(device.completed == 0)
        #expect(device.readBytes == 0 && device.writeBytes == 0)
        #expect(ram == snapshot)
        #expect(try Data(contentsOf: url) == Data(initial))
    }
}

@Test func pvShortReadReportsPartialCompletionAndPreservesSnapshot() throws {
    try pvImage { url, initial in
        let device = try PVBlockDevice(url: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 700)
        try file.close()
        var ram = [UInt8](repeating: 91, count: 2048)
        let snapshot = ram
        transfer(device, 1, offset: 17, count: 1024, ram: &ram)
        #expect(device.status == .ioError)
        #expect(device.completed == 700)
        #expect(device.readBytes == 700)
        #expect(Array(ram[17..<717]) == Array(initial[..<700]))
        #expect(ram[..<17].allSatisfy { $0 == 91 })
        #expect(ram[717...].allSatisfy { $0 == 91 })
        #expect(snapshot.allSatisfy { $0 == 91 })
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PV_WRITE_BENCHMARK"] != nil))
func pvSharedRAMWriteBenchmark() throws {
    try pvImage { url, _ in
        let device = try PVBlockDevice(url: url)
        for shared in [false, true] {
            var ram = [UInt8](repeating: 91, count: 8 * 1024 * 1024)
            transfer(device, 2, count: 65536, ram: &ram)
            var samples: [Double] = []
            var checksum = 0
            for _ in 0..<7 {
                let start = ProcessInfo.processInfo.systemUptime
                for i in 0..<100 {
                    if shared {
                        let snapshot = ram
                        withExtendedLifetime(snapshot) {
                            transfer(device, 2, count: 65536, ram: &ram)
                        }
                        checksum += Int(snapshot[i])
                    } else {
                        transfer(device, 2, count: 65536, ram: &ram)
                        checksum += Int(ram[i])
                    }
                }
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                #expect(device.status == .ok && device.completed == 65536)
            }
            #expect(checksum == 63700)
            #expect(try Data(contentsOf: url).prefix(65536) == Data(repeating: 91, count: 65536))
            print("PV write shared=\(shared) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(checksum)")
        }
        #expect(device.writeBytes == 1402 * 65536)
    }
}

/// Memory in pieces, as in a machine with small or missing banks: 1000 bytes, then what lies before them.
@Test func pvTransfersGoThroughMemoryInPieces() throws {
    try pvImage { url, initial in
        let device = try PVBlockDevice(url: url)
        var ram = [UInt8](repeating: 7, count: 4096), seen: [Int] = [], asked: [UInt32] = []
        let map: PVBlockDevice.Map = { address, count in
            asked.append(address)
            return count > 3000 ? nil : [2000..<min(3000, 2000 + count)] + (count > 1000 ? [100..<count - 900] : [])
        }
        func run(_ command: UInt32, sector: UInt32, _ count: UInt32) -> [Range<Int>] {
            for (offset, value) in [(24, sector), (28, 0x0500_0000), (32, count)] as [(UInt32, UInt32)] {
                #expect(device.writeRegister(value, at: offset, ram: &ram, ramBase: 0x0400_0000, map: map) == [])
            }
            return device.writeRegister(command, at: 36, ram: &ram, ramBase: 0x0400_0000, map: map)
        }
        device.transformRead = { bytes in seen.append(bytes.count); bytes[1000] ^= 0xFF }
        #expect(run(1, sector: 2, 1536) == [2000..<3000, 100..<636] && seen == [1536] && asked == [0x0500_0000])
        #expect(Array(ram[2000..<3000]) == Array(initial[1024..<2024]) && ram[100] == ~initial[2024])
        #expect(Array(ram[101..<636]) == Array(initial[2025..<2560]) && ram[..<100].allSatisfy { $0 == 7 } && ram[636..<2000].allSatisfy { $0 == 7 })
        #expect(run(2, sector: 9, 1536) == [] && device.status == .ok)
        #expect(Array(try Data(contentsOf: url)[4608..<6144]) == Array(ram[2000..<3000]) + Array(ram[100..<636]))
        // Some of it is not there: nothing moves. A piece that ends outside is the caller's mistake, and refused.
        let before = ram
        #expect(run(1, sector: 0, 3072) == [] && device.status == .invalidRange && ram == before)
        ram.removeLast(2000)
        #expect(run(1, sector: 0, 512) == [] && device.status == .invalidRange)
        // The image ends in the second piece.
        ram += [UInt8](repeating: 7, count: 2000)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 1100)
        try file.close()
        for index in 100..<636 { ram[index] = 9 }
        #expect(run(1, sector: 0, 1536) == [2000..<3000, 100..<200] && device.status == .ioError && device.completed == 1100)
        #expect(ram[200..<636].allSatisfy { $0 == 9 })          // no more than arrived
    }
}
