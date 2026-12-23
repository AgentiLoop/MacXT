import Darwin
import Foundation
import os
import Testing
@testable import EmulatorMedia

/// A drive made of bytes that notes how it is read, and cannot read some of its blocks.
private final class Drive: Sendable {
    let blockSize: Int, contents: Data, bad: Set<Int>
    let reads = OSAllocatedUnfairLock<[Range<Int>]>(initialState: [])

    init(blockSize: Int, contents: Data, bad: Set<Int> = []) { (self.blockSize, self.contents, self.bad) = (blockSize, contents, bad) }

    func store(byteCount: Int) -> DeviceStore {
        DeviceStore(blockSize: blockSize, byteCount: byteCount) { [self] target, offset in
            let blocks = offset / blockSize..<(offset + target.count) / blockSize
            #expect(offset % blockSize == 0 && target.count % blockSize == 0 && blocks.upperBound * blockSize <= contents.count)
            reads.withLock { $0.append(blocks) }
            guard bad.isDisjoint(with: blocks) else { return false }
            contents.copyBytes(to: target, from: offset..<offset + target.count)
            return true
        }
    }
}

private func read(_ store: DeviceStore, _ range: Range<Int>) -> Data? {
    var data = Data(count: range.count)
    return data.withUnsafeMutableBytes { store.read(into: $0, at: range.lowerBound) } ? data : nil
}

private func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }) }

@Test func aDriveIsReadAWindowAtATimeAndTheLastOnesAreKept() {
    let window = DeviceStore.windowBytes, blocks = window / 2048
    let contents = pattern(10 * window + 3 * 2048), drive = Drive(blockSize: 2048, contents: contents)
    let store = drive.store(byteCount: contents.count)
    // Small reads one after another, not on block boundaries: one journey.
    for at in stride(from: 100, to: window - 8192, by: 8192) { #expect(read(store, at..<at + 8192) == contents[at..<at + 8192]) }
    #expect(drive.reads.withLock { $0 } == [0..<blocks])
    // Across two windows, and to the end, where the last window is short.
    #expect(read(store, window - 10..<window + 10) == contents[window - 10..<window + 10])
    #expect(read(store, contents.count - 1..<contents.count) == contents.suffix(1))
    #expect(drive.reads.withLock { $0 } == [0..<blocks, blocks..<2 * blocks, 10 * blocks..<10 * blocks + 3])
    // Going back and forth between two windows while others come by keeps them; the oldest goes.
    for number in 2..<8 { _ = read(store, number * window..<number * window + 1) }
    let before = drive.reads.withLock { $0.count }
    _ = read(store, window..<window + 1)
    #expect(drive.reads.withLock { $0.count } == before)
    _ = read(store, 0..<1)
    #expect(drive.reads.withLock { $0.count } == before + 1)
}

@Test func aBadBlockSpoilsOnlyWhatNeedsIt() {
    // As a disc whose last blocks cannot be read, or a scratch: its neighbours still can.
    let contents = pattern(DeviceStore.windowBytes), drive = Drive(blockSize: 2048, contents: contents, bad: [20])
    let store = drive.store(byteCount: contents.count)
    #expect(read(store, 0..<20 * 2048) == contents[0..<20 * 2048])
    #expect(read(store, 21 * 2048..<21 * 2048 + 5) == contents[21 * 2048..<21 * 2048 + 5])
    #expect(read(store, 20 * 2048 + 7..<20 * 2048 + 8) == nil && read(store, 19 * 2048..<21 * 2048) == nil)
}

@Test func aRawCDAnswersWithItsUserData() {
    let count = 100, payload = pattern(count * 2048)
    var raw = Data()
    for sector in 0..<count {
        raw += Data(RawSector.sync + [0, 0, 0, sector == 90 ? 2 : 1])       // one of another mode, as an audio track's
        raw += payload[sector * 2048..<(sector + 1) * 2048] + Data(count: 288)
    }
    let store = Drive(blockSize: 2352, contents: raw).store(byteCount: count * 2048)
    #expect(read(store, 1000..<60_000) == payload[1000..<60_000])
    #expect(read(store, 89 * 2048..<90 * 2048) == payload[89 * 2048..<90 * 2048] && read(store, 90 * 2048..<90 * 2048 + 1) == nil)
    #expect(read(store, 91 * 2048..<100 * 2048) == payload[91 * 2048..<100 * 2048])
}

/// What was fetched ahead is the Mac's business: a change to the file after the first read in
/// its neighbourhood is what the next read gives.
@Test func aFileIsReadAsItIsNow() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let contents = pattern(3 * FileStore.window + 17)
    try contents.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let media = try Media(url: url)
    #expect(media.read(FileStore.window - 100..<FileStore.window + 100) == contents[FileStore.window - 100..<FileStore.window + 100])
    let other = try FileHandle(forWritingTo: url)
    try other.seek(toOffset: UInt64(FileStore.window + 5000))
    try other.write(contentsOf: Data([1, 2, 3]))
    try other.close()
    #expect(media.read(FileStore.window + 5000..<FileStore.window + 5003) == Data([1, 2, 3]))
    #expect(media.read(contents.count - 20..<contents.count) == contents.suffix(20))
}

@Test func aMediumLaidOutFromAnotherHasItsPiecesInOrder() {
    let base = pattern(1000)
    let media = Media(pieces: [.bytes(Data([1, 2, 3])[1...]), .zeros(0), .source(990..<1010), .zeros(5), .source(0..<100)], over: Media(data: base))
    let whole = Data([2, 3]) + base[990..<1000] + Data(count: 10) + Data(count: 5) + base[0..<100]
    #expect(media.byteCount == whole.count && !media.isWritable)
    for lower in 0...whole.count { for upper in lower...whole.count { #expect(media.read(lower..<upper) == whole[lower..<upper]) } }
}
