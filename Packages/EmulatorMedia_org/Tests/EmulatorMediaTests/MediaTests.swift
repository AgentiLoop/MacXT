import Foundation
import Testing
import EmulatorMedia

@Test func memoryIsReadOnlyAndRangeChecked() {
    let media = Media(data: Data([1, 2, 3, 4]))
    #expect(media.byteCount == 4)
    #expect(media.read(1..<3) == Data([2, 3]))
    #expect(media.read(0..<5) == nil)
    #expect(!media.write([9], at: 0))
}

@Test func fileRoundTrip() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([0, 0, 0, 0]).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let media = try Media(url: url, writable: true)
    #expect(media.write([0xA5, 0x5A], at: 1))
    #expect(media.read(0..<4) == Data([0, 0xA5, 0x5A, 0]))
}
