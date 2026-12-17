import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore

private let stale: UInt32 = 784_625_405 // 12 November 1994
private let now = 1_796_339_000         // 3 December 2026
private let superblock = 2 * 1024 + 8192 // front porch of two 1024-byte sectors

/// A disk with a NeXT label and the two superblock fields the kernel's clock check reads.
private func labelledDisk(time: UInt32 = stale) -> Data {
    var image = Data(repeating: 0, count: superblock + 8192)
    image.replaceSubrange(0..<4, with: Data("dlV3".utf8))
    image.replaceSubrange(92..<96, with: [0, 0, 4, 0])   // 1024-byte sectors
    image.replaceSubrange(112..<114, with: [0, 2])       // front porch
    image[188] = 0x61                                    // root partition a, base 0
    image.replaceSubrange(superblock + 32..<superblock + 36, with: bytes(time))
    image.replaceSubrange(superblock + 1372..<superblock + 1376, with: [0x00, 0x01, 0x19, 0x54])
    return image
}

private func bytes(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }

private func read(_ target: inout SCSITarget, block: Int, count: Int) -> Data {
    target.execute([0x28, 0, 0, 0, 0, UInt8(block), 0, 0, UInt8(count), 0]).data
}

private func write(_ target: inout SCSITarget, block: Int, _ data: [UInt8]) -> Bool {
    target.execute([0x2A, 0, 0, 0, 0, UInt8(block), 0, 0, 1, 0]).dataOut == 512 && target.write(data)
}

/// `fs_time` of the superblock that `data` starts with.
private func time(in data: Data) -> UInt32 {
    data[data.startIndex + 32..<data.startIndex + 36].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
}

@Test func staleRootFileSystemTimeReadsAsTheClockTime() throws {
    let image = labelledDisk()
    var plain = try SCSITarget(image: image, medium: .disk)
    #expect(time(in: read(&plain, block: superblock / 512, count: 16)) == stale)

    var target = try SCSITarget(image: image, medium: .disk)
    target.clockTime = now
    let data = read(&target, block: superblock / 512, count: 16)
    #expect(time(in: data) == UInt32(now - 60))
    // Nothing else in the superblock changes, nor a read that starts before it.
    #expect(data[..<32] == image[superblock..<superblock + 32] && data[36...] == image[(superblock + 36)...])
    let whole = read(&target, block: 0, count: image.count / 512)
    #expect(time(in: whole[superblock...]) == UInt32(now - 60) && whole[..<superblock] == image[..<superblock])
    // A read without the superblock's magic number is not recognised as one.
    #expect(time(in: read(&target, block: superblock / 512, count: 1)) == stale)
}

@Test func recentOrUnlabelledFileSystemTimeIsLeftAlone() throws {
    for recent in [UInt32(now - 59 * 86_400), UInt32(now + 59 * 86_400)] {
        var target = try SCSITarget(image: labelledDisk(time: recent), medium: .disk)
        target.clockTime = now
        #expect(time(in: read(&target, block: superblock / 512, count: 16)) == recent)
    }
    var unlabelled = labelledDisk()
    unlabelled.replaceSubrange(0..<4, with: [0, 0, 0, 0])
    var noMagic = labelledDisk()
    noMagic[superblock + 1375] = 0
    for image in [unlabelled, noMagic] {
        var target = try SCSITarget(image: image, medium: .disk)
        target.clockTime = now
        #expect(time(in: read(&target, block: superblock / 512, count: 16)) == stale)
    }
}

@Test func writableDiskKeepsItsBytesUntilTheGuestWritesThem() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-clock-\(UUID().uuidString).img")
    let image = labelledDisk()
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var target = try SCSITarget(writableDisk: url)
    target.clockTime = now
    #expect(time(in: read(&target, block: superblock / 512, count: 16)) == UInt32(now - 60))
    #expect(try Data(contentsOf: url) == image)

    // The guest writes the superblock with its own time: that is what reads return.
    var first = [UInt8](image[superblock..<superblock + 512])
    first.replaceSubrange(32..<36, with: bytes(UInt32(now + 5)))
    #expect(write(&target, block: superblock / 512, first))
    #expect(time(in: read(&target, block: superblock / 512, count: 16)) == UInt32(now + 5))

    // A new label moves the root partition: the old superblock is no longer one.
    target = try SCSITarget(image: image, medium: .disk) // Release the writable image's exclusive lock.
    var stored = try Data(contentsOf: url)
    stored.replaceSubrange(superblock + 32..<superblock + 36, with: bytes(stale))
    try stored.write(to: url)
    target = try SCSITarget(writableDisk: url)
    target.clockTime = now
    #expect(time(in: read(&target, block: superblock / 512, count: 16)) == UInt32(now - 60))
    var label = [UInt8](image[0..<512])
    label[113] = 4
    #expect(write(&target, block: 0, label))
    #expect(time(in: read(&target, block: superblock / 512, count: 16)) == stale)
}
