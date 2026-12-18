import CryptoKit
import Darwin
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func converterFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-converter-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

private func converterImage() -> Data {
    var bytes = Data(count: 1024 * 1024)
    func put(_ value: Int, _ at: Int, _ count: Int) {
        for n in 0..<count { bytes[at + n] = UInt8(truncatingIfNeeded: value >> ((count - n - 1) * 8)) }
    }
    bytes.replaceSubrange(0..<4, with: Data("dlV3".utf8))
    put(1024, 92, 4)
    put(160, 112, 2)
    bytes[188] = 97
    put(864, 194, 4)
    let sum = stride(from: 0, to: 558, by: 2).reduce(0) { $0 + Int(bytes[$1]) * 256 + Int(bytes[$1 + 1]) }
    put((sum + (sum >> 16)) & 0xffff, 558, 2)
    put(0x011954, 163840 + 8192 + 1372, 4)
    bytes[163840 + 8192 + 209] = 1
    return bytes
}

@Test func ssdConverterRejectsUnknownAndTruncatedKernels() {
    for data in [Data(), Data(count: 28), Data("not a kernel".utf8)] {
        #expect(throws: SSDConverter.Failure.self) { try SSDConverter.patchedKernel(data) }
    }
}

@Test func ssdConverterPreservesSourceAndDestinationOnFailure() throws {
    let folder = try converterFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("source.img")
    let target = folder.appendingPathComponent("converted")
    let original = converterImage()
    try original.write(to: source)
    #expect(throws: SSDConverter.Failure.self) { try SSDConverter.convert(source: source, folder: target, helper: nil) }
    #expect(!FileManager.default.fileExists(atPath: target.path))
    for helper in ["/usr/bin/false", "/usr/bin/true"] {
        #expect(throws: SSDConverter.Failure.self) {
            try SSDConverter.convert(source: source, folder: target, helper: URL(fileURLWithPath: helper))
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(try Data(contentsOf: source) == original)
    }
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let sentinel = target.appendingPathComponent("keep.txt")
    try Data("keep".utf8).write(to: sentinel)
    #expect(throws: SSDConverter.Failure.self) {
        try SSDConverter.convert(source: source, folder: target, helper: URL(fileURLWithPath: "/usr/bin/true"))
    }
    #expect(try Data(contentsOf: sentinel) == Data("keep".utf8))
    #expect(try Data(contentsOf: source) == original)
}

@Test func ssdConverterRejectsLockedDirtyAndHardLinkedImages() throws {
    let folder = try converterFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("source.img")
    let target = folder.appendingPathComponent("converted")
    let helper = URL(fileURLWithPath: "/usr/bin/true")
    var image = converterImage()
    try image.write(to: source)
    let lock = try FileHandle(forReadingFrom: source)
    #expect(flock(lock.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
    #expect(throws: SSDConverter.Failure.self) { try SSDConverter.convert(source: source, folder: target, helper: helper) }
    try lock.close()
    image[163840 + 8192 + 209] = 2
    try image.write(to: source)
    #expect(throws: SSDConverter.Failure.self) { try SSDConverter.convert(source: source, folder: target, helper: helper) }
    try converterImage().write(to: source)
    try FileManager.default.linkItem(at: source, to: folder.appendingPathComponent("alias.img"))
    #expect(throws: SSDConverter.Failure.self) { try SSDConverter.convert(source: source, folder: target, helper: helper) }
    #expect(!FileManager.default.fileExists(atPath: target.path))
}

/// Makes and repairs a disposable source copy; never modifies the supplied fixture.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_CONVERTER_HD"] != nil))
func ssdConverterRealImage() throws {
    let env = ProcessInfo.processInfo.environment
    let fixture = URL(fileURLWithPath: try #require(env["MACXT_CONVERTER_HD"]))
    let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/first-aid/nextufs")
    let folder = try converterFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("source.img")
    if clonefile(fixture.path, source.path, 0) != 0 { try FileManager.default.copyItem(at: fixture, to: source) }
    try DiskFirstAid.prepare(source, checker: helper)
    let before = try SHA256.hash(data: Data(contentsOf: source, options: .mappedIfSafe))
    let destination = env["MACXT_CONVERTER_OUTPUT"].map { URL(fileURLWithPath: $0) }
        ?? folder.appendingPathComponent("pair")
    let pair = try SSDConverter.convert(source: source, folder: destination, helper: helper)
    #expect(try SHA256.hash(data: Data(contentsOf: source, options: .mappedIfSafe)) == before)
    for image in [pair.ssd, pair.bootstrap] {
        let file = try FileHandle(forReadingFrom: image)
        defer { try? file.close() }
        #expect(try DiskFirstAid.volume(in: file)?.state == 1)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() == ["ReadMe.txt", "bootstrap.img", "ssd.img"])
    print("CONVERTED PAIR: \(destination.path)")
}
