import Foundation
import Testing
import NVStore

@Test func nvramRejectsZeroComputedChecksumLikePre2() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    for stored: [UInt8] in [[0, 0], [255, 255]] {
        var bytes = [UInt8](repeating: 255, count: 30) + stored
        #expect(!NVStore.checksumHolds(bytes))
        try Data(bytes).write(to: file)
        #expect(NVStore.load(file) == nil)
        bytes[0] = 254
        bytes[30] = 1
        bytes[31] = 0
        #expect(NVStore.checksumHolds(bytes))
    }
    let emptyWithChecksum = [UInt8](repeating: 0, count: 30) + [255, 255]
    #expect(NVStore.checksumHolds(emptyWithChecksum))
}
