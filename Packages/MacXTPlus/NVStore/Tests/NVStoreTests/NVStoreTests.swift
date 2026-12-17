import Foundation
import Testing
@testable import NVStore

private func signed(_ bytes: [UInt8]) -> [UInt8] {
    var b = bytes
    var sum = stride(from: 0, to: 30, by: 2).reduce(0) { $0 + Int(b[$1]) << 8 + Int(b[$1 + 1]) }
    while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
    let check = UInt16(sum) ^ 0xFFFF
    b[30] = UInt8(check >> 8); b[31] = UInt8(check & 255)
    return b
}

@Test func savesAndLoadsTheSameBytes() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nv-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: url) }
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes[18] = 0x66; bytes[19] = 0x64
    let good = signed(bytes)
    try NVStore.save(good, to: url)
    #expect(NVStore.load(url) == good)
}

@Test func refusesMissingShortOrBadFiles() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nv-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(NVStore.load(url) == nil)
    try Data(repeating: 0, count: 31).write(to: url)
    #expect(NVStore.load(url) == nil)
    var bad = signed([UInt8](repeating: 1, count: 32))
    bad[5] ^= 0xFF
    try Data(bad).write(to: url)
    #expect(NVStore.load(url) == nil)
    try NVStore.save([1, 2, 3], to: url)
    #expect(try Data(contentsOf: url) == Data(bad))
}
