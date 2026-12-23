import Foundation
import Testing
import EmulatorMedia

@Suite struct DiskImageToolsTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fixture(at url: URL) throws {
        var label = Data(count: 7680)
        label.replaceSubrange(0..<4, with: Data("dlV3".utf8))
        label.replaceSubrange(12..<24, with: Data("OPENSTEP_4.2".utf8))
        label[0x5e] = 8
        label[0x7f] = 0x10
        label[0x83] = 0x30
        label.replaceSubrange(0x84..<0x8f, with: Data("mach_kernel".utf8))
        let sum = stride(from: 0, to: 558, by: 2).reduce(UInt32(0)) {
            $0 + (UInt32(label[$1]) << 8) + UInt32(label[$1 + 1])
        }
        let checksum = UInt16(truncatingIfNeeded: sum + (sum >> 16))
        label[558] = UInt8(checksum >> 8)
        label[559] = UInt8(truncatingIfNeeded: checksum)
        label[7] = 4
        try Data([0x80, 0, 0, 0]).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: 512_180_224)
        try file.seek(toOffset: 8192)
        try file.write(contentsOf: label)
        try file.seek(toOffset: 0x18000)
        try file.write(contentsOf: Data([0xfe, 0xed, 0xfa, 0xce, 0, 0, 0, 6, 0, 0, 0, 1,
                                       0, 0, 0, 5, 0, 0, 0, 4, 0, 0, 2, 0x78, 0, 0, 0, 1]))
    }

    @Test func blankSizeZerosAndNoOverwrite() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("disk.img")
        try DiskImageTools.createBlankHardDisk(at: url, mebibytes: 1024)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        #expect(try file.seekToEnd() == 1_073_741_824)
        for offset: UInt64 in [0, 536_870_912, 1_073_741_312] {
            try file.seek(toOffset: offset)
            #expect(try file.read(upToCount: 512) == Data(count: 512))
        }
        #expect(throws: (any Error).self) { try DiskImageTools.createBlankHardDisk(at: url, mebibytes: 16) }
        #expect(try file.seekToEnd() == 1_073_741_824)
        let link = dir.appendingPathComponent("link.img")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: (any Error).self) { try DiskImageTools.createBlankHardDisk(at: link, mebibytes: 16) }
        for size in [-1, 0, 15, 2049, Int.max] {
            #expect(throws: DiskImageTools.ImageError.self) {
                try DiskImageTools.createBlankHardDisk(at: dir.appendingPathComponent("invalid.img"), mebibytes: size)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("invalid.img").path))
    }

    @Test func repairChangesOnlyPrimaryLabelAndPreservesSource() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.iso"), copy = dir.appendingPathComponent("copy.iso")
        try fixture(at: source)
        try DiskImageTools.validateOpenStepCD(at: source)
        try DiskImageTools.createBootableOpenStepCopy(from: source, to: copy)
        let original = try FileHandle(forReadingFrom: source), repaired = try FileHandle(forReadingFrom: copy)
        defer { try? original.close(); try? repaired.close() }
        #expect(try original.read(upToCount: 4) == Data([0x80, 0, 0, 0]))
        let label = try #require(try repaired.read(upToCount: 7680))
        #expect(label.prefix(8) == Data([0x64, 0x6c, 0x56, 0x33, 0, 0, 0, 0]))
        #expect(label[0x7c..<0x84] == Data([0, 0, 0, 0x30, 255, 255, 255, 255]))
        #expect(label[0x84..<0x94] == Data("sdmach".utf8) + Data(count: 10))
        let sum = stride(from: 0, to: 558, by: 2).reduce(UInt32(0)) {
            $0 + (UInt32(label[$1]) << 8) + UInt32(label[$1 + 1])
        }
        #expect(UInt16(truncatingIfNeeded: sum + (sum >> 16)) == UInt16(label[558]) << 8 | UInt16(label[559]))
        try original.seek(toOffset: 7680)
        while let chunk = try original.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            #expect(try repaired.read(upToCount: chunk.count) == chunk)
        }
        #expect(try repaired.seekToEnd() == 512_180_224)
        #expect(throws: (any Error).self) { try DiskImageTools.createBootableOpenStepCopy(from: source, to: source) }
        #expect(throws: (any Error).self) { try DiskImageTools.createBootableOpenStepCopy(from: source, to: copy) }
        #expect(try original.seekToEnd() == 512_180_224)
    }

    @Test func rejectsUnsupportedOrCorruptImagesBeforeCreatingOutput() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.iso"), copy = dir.appendingPathComponent("copy.iso")
        // Label magic, identity, geometry, checksum, loader CPU, and truncation.
        for offset: UInt64 in [8192, 8204, 8192 + 0x5e, 8192 + 558, 0x18000 + 7] {
            try fixture(at: source)
            let file = try FileHandle(forWritingTo: source)
            try file.seek(toOffset: offset)
            try file.write(contentsOf: Data([0xff]))
            try file.close()
            #expect(throws: DiskImageTools.ImageError.self) {
                try DiskImageTools.createBootableOpenStepCopy(from: source, to: copy)
            }
            #expect(!FileManager.default.fileExists(atPath: copy.path))
        }
        try Data(count: 4096).write(to: source)
        #expect(throws: DiskImageTools.ImageError.self) { try DiskImageTools.validateOpenStepCD(at: source) }
    }

    @Test func localVerifiedCDMatchesEarlierBootedCopy() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["MACXT_OPENSTEP_SOURCE"], let reference = env["MACXT_OPENSTEP_REFERENCE"] else { return }
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("repaired.iso")
        try DiskImageTools.createBootableOpenStepCopy(from: URL(fileURLWithPath: source), to: copy)
        let actual = try FileHandle(forReadingFrom: copy)
        let expected = try FileHandle(forReadingFrom: URL(fileURLWithPath: reference))
        defer { try? actual.close(); try? expected.close() }
        #expect(try actual.seekToEnd() == expected.seekToEnd())
        try actual.seek(toOffset: 0)
        try expected.seek(toOffset: 0)
        while let chunk = try actual.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            #expect(try expected.read(upToCount: chunk.count) == chunk)
        }
    }

    /// The copy may share the original's blocks on the disk, but nothing else: it can be written
    /// though the original is locked and for reading only, and writing it leaves that alone.
    @Test func aCopyOfALockedCDIsAnOrdinaryFile() throws {
        let dir = try folder()
        let source = dir.appendingPathComponent("cd.iso"), copy = dir.appendingPathComponent("copy.iso")
        defer { _ = chflags(source.path, 0); try? FileManager.default.removeItem(at: dir) }
        try fixture(at: source)
        #expect(chmod(source.path, 0o444) == 0 && chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
        try DiskImageTools.createBootableOpenStepCopy(from: source, to: copy)
        var info = stat()
        #expect(stat(copy.path, &info) == 0 && info.st_mode & 0o777 == 0o600 && info.st_flags & UInt32(UF_IMMUTABLE) == 0)
        let file = try FileHandle(forUpdating: copy)
        try file.seek(toOffset: 100_000)
        try file.write(contentsOf: Data([7]))
        try file.close()
        let original = try FileHandle(forReadingFrom: source)
        defer { try? original.close() }
        #expect(try original.read(upToCount: 4) == Data([0x80, 0, 0, 0]))
        try original.seek(toOffset: 100_000)
        #expect(try original.read(upToCount: 1) == Data([0]))
        #expect(throws: (any Error).self) { try DiskImageTools.createBootableOpenStepCopy(from: source, to: copy) }
    }
}
