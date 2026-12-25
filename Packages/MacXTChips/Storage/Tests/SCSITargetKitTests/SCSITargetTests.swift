import Foundation
import Testing
import SCSITargetKit

private func read10(_ lba: UInt32, count: UInt16 = 1) -> [UInt8] {
    [0x28, 0] + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: lba >> $0) }
        + [0, UInt8(count >> 8), UInt8(truncatingIfNeeded: count), 0]
}
private func sense(_ target: inout SCSITarget, length: UInt8 = 18) -> Data {
    target.execute([3, 0, 0, 0, length, 0]).data
}
private func word(_ data: Data, _ offset: Int) -> UInt32 {
    data[offset..<(offset + 4)].reduce(0) { $0 << 8 | UInt32($1) }
}

@Test func scsiImageValidationAndSlices() throws {
    for size in [0, 1, 511, 513] {
        #expect(throws: SCSITarget.ImageError.self) {
            _ = try SCSITarget(image: Data(repeating: 0, count: size), medium: .disk)
        }
    }
    #expect(throws: SCSITarget.ImageError.self) {
        _ = try SCSITarget(image: Data(repeating: 0, count: 512), medium: .cdROM)
    }
    let original = Data((0..<1024).map { UInt8(truncatingIfNeeded: $0) })
    var target = try SCSITarget(image: original[512..<1024], medium: .disk)
    #expect(target.execute(read10(0)).data == original[512..<1024])
    #expect(target.execute(read10(0)).data.startIndex == 0)
}

@Test func scsiInquiryAndCapacity() throws {
    for medium in [SCSITarget.Medium.disk, .cdROM] {
        var target = try SCSITarget(image: Data(repeating: 0, count: 8192), medium: medium)
        let inquiry = target.execute([0x12, 0, 0, 0, 255, 0])
        #expect(inquiry.status == 0 && inquiry.message == 0)
        #expect(inquiry.data.count == 36)
        #expect(inquiry.data[0] == (medium == .disk ? 0 : 5))
        #expect(inquiry.data[1] == (medium == .disk ? 0 : 0x80))
        #expect(inquiry.data[2] == 2 && inquiry.data[3] == 2)     // SCSI-2, and its response format
        #expect(inquiry.data[4] == 31 && inquiry.data[7] == 0)
        #expect(String(decoding: inquiry.data[8..<16], as: UTF8.self) == "MacXT   ")
        for allocation: UInt8 in [0, 1, 5, 36, 255] {
            #expect(target.execute([0x12, 0, 0, 0, allocation, 0]).data == inquiry.data.prefix(Int(allocation)))
        }
        #expect(target.execute([0x12, 0x20, 0, 0, 36, 0]).data[0] == 0x7F)
        let capacity = target.execute([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(capacity.status == 0 && capacity.data.count == 8)
        #expect(word(capacity.data, 0) == UInt32(target.blockCount - 1))
        #expect(word(capacity.data, 4) == UInt32(target.blockSize))
        #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 0)
    }
}

@Test func scsiReadBoundariesAndZeroCounts() throws {
    let image = Data((0..<(512 * 257)).map { UInt8(truncatingIfNeeded: ($0 / 512) ^ ($0 % 512)) })
    var target = try SCSITarget(image: image, medium: .disk)
    #expect(target.execute([8, 0, 0, 1, 0, 0]).data == image[512...]) // READ(6): zero means 256
    #expect(target.execute(read10(0, count: 0)).data.isEmpty)
    #expect(target.execute(read10(UInt32.max, count: 0)).status == 0)
    #expect(target.execute(read10(255, count: 2)).data == image[(255 * 512)...])
    #expect(target.execute(read10(257)).status == 2)
    let pastEnd = sense(&target)
    #expect(pastEnd[0] == 0xF0 && pastEnd[2] == 5 && pastEnd[12] == 0x21)
    #expect(word(pastEnd, 3) == 257)
    #expect(target.execute(read10(256, count: 2)).data.isEmpty) // reject whole out-of-range request
    #expect(word(sense(&target), 3) == 257)
    #expect(target.execute(read10(UInt32.max, count: UInt16.max)).status == 2)
    #expect(word(sense(&target), 3) == UInt32.max)
    #expect(target.execute([8, 0x1F, 0xFF, 0xFF, 1, 0]).status == 2)
    #expect(word(sense(&target), 3) == 0x1F_FFFF)
}

@Test func scsiCheckConditionAndReset() throws {
    var target = try SCSITarget(image: Data(repeating: 0xA5, count: 2048), medium: .disk)
    let invalid: [[UInt8]] = [[], [8], [0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0],
                             [0, 0, 0, 0, 0, 1], [0x12, 1, 0, 0, 36, 0],
                             [0x25, 0, 0, 0, 0, 0, 0, 0, 1, 0],
                             [0x28, 1, 0, 0, 0, 0, 0, 0, 1, 0]]
    for cdb in invalid {
        #expect(target.execute(cdb).status == 2)
        #expect(sense(&target)[12] == 0x24)
    }
    #expect(target.execute([0xFF]).status == 2)
    #expect(sense(&target, length: 0).isEmpty)              // room for none: none, and the sense is taken
    #expect(sense(&target)[2] == 0)
    #expect(target.execute([0xFF]).status == 2)
    #expect(target.execute([0x12, 0, 0, 0, 36, 0]).status == 0) // inquiry preserves pending sense
    let pending = sense(&target)
    #expect(pending[0] == 0x70 && pending[2] == 5 && pending[12] == 0x20)
    #expect(sense(&target)[2] == 0)
    #expect(target.execute([0, 0x20, 0, 0, 0, 0]).status == 2)
    #expect(sense(&target)[12] == 0x25)
    #expect(target.execute([0x0A, 0, 0, 0, 1, 0]).status == 2)
    let protected = sense(&target)
    #expect(protected[2] == 7 && protected[12] == 0x27)
    #expect(target.execute([0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0]).status == 2)
    target.reset()
    #expect(sense(&target)[2] == 0)
    #expect(target.execute(read10(0)).data == Data(repeating: 0xA5, count: 512))
}

@Test func scsiImageFileIsUnchanged() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let image = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0) })
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var target = try SCSITarget(url: url, medium: .cdROM)
    #expect(target.execute(read10(1)).data == image[2048...])
    #expect(target.execute([0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0]).status == 2)
    #expect(try Data(contentsOf: url) == image)
    #expect(throws: (any Error).self) {
        _ = try SCSITarget(url: url.appendingPathComponent("missing"), medium: .disk)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"] != nil))
func scsiSuppliedMediaReadback() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"]))
    for name in ["user.iso", "developer.iso"] {
        let url = folder.appendingPathComponent(name)
        var target = try SCSITarget(url: url, medium: .cdROM)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        for lba in [UInt32(0), 16, UInt32(target.blockCount - 1)] {
            try file.seek(toOffset: UInt64(lba) * 2048)
            let expected = try file.read(upToCount: 2048)
            let reply = target.execute(read10(lba))
            #expect(reply.status == 0 && reply.data == expected)
        }
        #expect(target.execute(read10(0)).data.prefix(4) == Data("dlV3".utf8))
        #expect(target.execute(read10(16)).data.prefix(4) == Data([0xFE, 0xED, 0xFA, 0xCE]))
        let capacity = target.execute([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        print("SCSI media \(name): \(target.blockCount) blocks of \(target.blockSize), last LBA \(word(capacity.data, 0))")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCSI_BENCHMARK"] == "1"))
func scsiReadBenchmark() throws {
    let image = Data((0..<(8 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    var target = try SCSITarget(image: image, medium: .disk)
    target.clockTime = 1_000_000
    var checksum = 0
    let start = ProcessInfo.processInfo.systemUptime
    for n in 0..<20_000 {
        let reply = target.execute(read10(UInt32(n * 16 % 16_000), count: 128))
        checksum &+= Int(reply.data[reply.data.startIndex + n % 65_536])
    }
    print(String(format: "SCSI BENCH read10 %.6f s checksum %d", ProcessInfo.processInfo.systemUptime - start, checksum))
}
