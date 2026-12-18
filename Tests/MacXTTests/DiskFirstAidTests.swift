import Darwin
import Foundation
import Testing
import EmulatorMedia
@testable import MacXTCore
@testable import MacXTMachine

private func aidFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-first-aid-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func aidImage(state: UInt8) -> Data {
    var bytes = Data(count: 32768)
    func put(_ value: UInt64, at offset: Int, count: Int) {
        for i in 0..<count { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> ((count - i - 1) * 8)) }
    }
    bytes.replaceSubrange(0..<4, with: Data("dlV3".utf8))
    put(1024, at: 92, count: 4)
    bytes[188] = 97
    put(32, at: 194, count: 4)
    let sum = stride(from: 0, to: 558, by: 2).reduce(UInt64(0)) { $0 + UInt64(bytes[$1]) * 256 + UInt64(bytes[$1 + 1]) }
    put((sum + (sum >> 16)) & 0xffff, at: 558, count: 2)
    put(0x011954, at: 8192 + 1372, count: 4)
    bytes[8192 + 209] = state
    return bytes
}

@Test func firstAidSkipsBlankAndCleanWithoutHelperOrWrites() throws {
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    for data in [Data(count: 32768), aidImage(state: 1)] {
        try data.write(to: image)
        let before = try FileManager.default.attributesOfItem(atPath: image.path)
        #expect(try DiskFirstAid.prepare(image, checker: nil) == nil)
        #expect(try Data(contentsOf: image) == data)
        #expect(try FileManager.default.attributesOfItem(atPath: image.path)[.modificationDate] as? Date == before[.modificationDate] as? Date)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["disk.img"])
    }
}

@Test func firstAidFailurePreservesOriginal() throws {
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    let dirty = aidImage(state: 2)
    try dirty.write(to: image)
    for checker in [nil, URL(fileURLWithPath: "/usr/bin/false"), URL(fileURLWithPath: "/usr/bin/true")] {
        #expect(throws: (any Error).self) { try DiskFirstAid.prepare(image, checker: checker) }
        #expect(try Data(contentsOf: image) == dirty)
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(!names.contains { $0.hasSuffix(".bak") || $0.hasPrefix(".MacXT-") })
    #expect(names.filter { $0.hasSuffix(".log") }.count == 2)
}

@Test func firstAidRefusesMalformedImagesAndHardLinks() throws {
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    var badLabel = aidImage(state: 2)
    badLabel[558] ^= 1
    var badSuperblock = aidImage(state: 2)
    badSuperblock[8192 + 1372] = 255
    for data in [Data(count: 10), badLabel, badSuperblock] {
        try data.write(to: image)
        #expect(throws: (any Error).self) { try DiskFirstAid.prepare(image) }
        #expect(try Data(contentsOf: image) == data)
    }
    try aidImage(state: 1).write(to: image)
    try FileManager.default.linkItem(at: image, to: folder.appendingPathComponent("link.img"))
    #expect(throws: (any Error).self) { try DiskFirstAid.prepare(image) }
}

@Test func firstAidAndWritableMediaExcludeOneAnother() throws {
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    try aidImage(state: 1).write(to: image)
    do {
        let media = try Media(url: image, writable: true)
        try withExtendedLifetime(media) {
            #expect(throws: (any Error).self) { try DiskFirstAid.prepare(image) }
            #expect(throws: (any Error).self) { try Media(url: image, writable: true) }
        }
    }
    #expect(try DiskFirstAid.prepare(image) == nil)
    let locked = try FileHandle(forUpdating: image)
    defer { try? locked.close() }
    #expect(flock(locked.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
    #expect(throws: (any Error).self) { try Media(url: image, writable: true) }
}

@MainActor @Test func firstAidSessionWaitsRejectsRepeatedStartAndChangedSetup() async throws {
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    let rom = folder.appendingPathComponent("test.rom")
    try Data(count: 32768).write(to: image)
    var program = Data(count: 65536)
    program.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    program.replaceSubrange(256..<258, with: [0x60, 0xfe])
    try program.write(to: rom)
    let session = EmulatorSession(arguments: ["MacXT"])
    session.networkOn = false
    session.soundOn = false
    session.romURL = rom
    session.hardDiskURL = image
    session.start()
    #expect(session.checkingDisk && !session.hasMachine)
    #expect(session.notice == EmulatorSession.firstAidNotice)
    session.start()
    session.hardDiskURL = nil
    var deadline = Date().addingTimeInterval(60)
    while session.checkingDisk, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!session.checkingDisk && !session.hasMachine)
    #expect(session.notice?.contains("setup changed") == true)
    session.hardDiskURL = image
    session.start()
    deadline = Date().addingTimeInterval(60)
    while session.checkingDisk, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!session.checkingDisk && session.hasMachine && session.notice == nil)
    session.togglePause()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_FIRST_AID_FIXTURE"] != nil))
func firstAidRepairsDisposableRealFilesystemAndKeepsBackup() throws {
    let fixture = try #require(ProcessInfo.processInfo.environment["MACXT_FIRST_AID_FIXTURE"])
    let checker = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/first-aid/nextufs")
    let folder = try aidFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = folder.appendingPathComponent("disk.img")
    #expect(clonefile(fixture, image.path, 0) == 0)
    let file = try FileHandle(forUpdating: image)
    let initial = try #require(try DiskFirstAid.volume(in: file))
    try file.seek(toOffset: initial.superblock + 209)
    try file.write(contentsOf: Data([2]))
    try file.close()
    let backup = try #require(try DiskFirstAid.prepare(image, checker: checker))
    let repaired = try FileHandle(forReadingFrom: image)
    let original = try FileHandle(forReadingFrom: backup)
    defer { try? repaired.close(); try? original.close() }
    #expect(try DiskFirstAid.volume(in: repaired)?.state == 1)
    #expect(try DiskFirstAid.volume(in: original)?.state == 2)
    #expect(try DiskFirstAid.prepare(image, checker: checker) == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".bak") }.count == 1)
}
