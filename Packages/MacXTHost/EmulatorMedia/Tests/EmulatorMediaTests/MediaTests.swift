import Foundation
import Testing
@testable import EmulatorMedia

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

/// A scripted system call: each entry is what one call returns (-1 with EINTR for nil).
private func transfer(_ count: Int, _ script: [Int?]) -> (whole: Bool, offsets: [Int]) {
    var calls = script.makeIterator(), offsets: [Int] = []
    let whole = Transfer.complete(count) { done in
        offsets.append(done)
        guard let next = calls.next() else { errno = EIO; return -1 }
        guard let moved = next else { errno = EINTR; return -1 }
        return moved
    }
    return (whole, offsets)
}

@Test func transfersContinueAfterShortAndInterruptedCalls() {
    // One call does it all.
    #expect(transfer(8, [8]) == (true, [0]))
    // A short call is continued at the byte where it stopped.
    #expect(transfer(8, [3, 5]) == (true, [0, 3]))
    // An interrupted call is made again at the same place, any number of times.
    #expect(transfer(8, [nil, 3, nil, nil, 5]) == (true, [0, 0, 3, 3, 3]))
    // Nothing to move needs no call.
    #expect(transfer(0, []) == (true, []))
}

@Test func transfersFailOnErrorsAndOnNoProgress() {
    // End of file, or a device that moves nothing: not retried for ever.
    #expect(transfer(8, [3, 0]) == (false, [0, 3]))
    // Any error other than an interruption.
    #expect(transfer(8, [3]) == (false, [0, 3]))
}

@Test func fileTransfersLargerThanOneCallArriveWhole() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let size = 3 << 20
    try Data(count: size).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let media = try Media(url: url, writable: true)
    let pattern = (0..<size - 2).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
    #expect(media.write(pattern, at: 1))
    #expect(media.read(1..<size - 1) == Data(pattern))
    #expect(media.read(0..<1) == Data([0]) && media.read(size - 1..<size) == Data([0]))
    // Past the end is refused before any call is made.
    #expect(media.read(size - 1..<size + 1) == nil && !media.write([1, 2], at: size - 1))
}

@Test func mediaCountsTransfersForTheDriveLight() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(count: 4096).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let media = try Media(url: url, writable: true)
    #expect(media.activity == 0)
    _ = media.read(0..<512)
    _ = media.read(0..<0)
    #expect(media.activity == 1)
    #expect(media.write([1, 2, 3], at: 0))
    #expect(media.activity == 2)
}
