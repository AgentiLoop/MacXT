import Foundation
import Testing
import SCSITargetKit
@testable import NCR53C90SCSI

@Test func theQueueKeepsOrderRoundItsEnd() {
    var queue = ByteQueue()
    for byte in UInt8(0)..<10 {
        let fits = queue.push(byte)
        #expect(fits)
    }
    let first = (0..<11).map { _ in queue.pop() }
    #expect(first == (0..<10).map { UInt8($0) } + [nil])
    for byte in UInt8(20)..<36 {
        let fits = queue.push(byte)
        #expect(fits)
    }
    let fits = queue.push(99)
    #expect(!fits && queue.count == 16)
    let all = queue.popAll()
    #expect(all == Array(20..<35) + [99] && queue.isEmpty)
}

/// Every one of the 128 codes, against the manual's groups.
@Test func commandsAreLegalByGroup() {
    let codes = 0..<UInt8(128)
    let free = codes.filter { ChipCommand(code: $0).isLegal(withTargetOnBus: false) }
    let connected = codes.filter { ChipCommand(code: $0).isLegal(withTargetOnBus: true) }
    #expect(free == [0, 1, 2, 3, 4, 7] + Array(0x40...0x46))
    #expect(connected == [0, 1, 2, 3, 4, 7, 0x10, 0x11, 0x12, 0x18, 0x1A, 0x1B])
}

/// Sixteen bytes at a time give the same bytes as one at a time, up to an end off a line.
@Test func aNexusGivesItsBytesInLinesOrOneByOne() throws {
    let image = Data((0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 3) })
    var target = try SCSITarget(image: image, medium: .disk)
    let reply = target.execute([0x08, 0, 0, 0, 2, 0])
    var nexus = Nexus(id: 0, target: target, reply: reply), bytes: [UInt8] = []
    let skipped = nexus.skip(atMost: 5)
    #expect(skipped == 5)
    for limit in [1, 16, 7, 40, 0] {
        let next = nexus.nextBytes(atMost: limit)
        #expect(next.count == min(limit, 16))
        for index in 0..<next.count { bytes.append(next.bytes[index]) }
    }
    if let byte = nexus.nextByte() { bytes.append(byte) }
    while case let next = nexus.nextBytes(atMost: 16), next.count > 0 {
        for index in 0..<next.count { bytes.append(next.bytes[index]) }
    }
    let past = nexus.nextByte()
    #expect(bytes == Array(image[5...]) && nexus.phase == .status && past == nil)
}

/// A target that goes away in the middle of its data ends them with CHECK CONDITION, and the
/// bytes after the refused write are not taken.
@Test func aRefusedWriteEndsTheDataInTheMiddle() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-nexus-\(UUID().uuidString).img")
    try Data(count: 512 * 256).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var disk = try SCSITarget(writableDisk: url)
    let reply = disk.execute([0x2A, 0, 0, 0, 0, 0, 0, 0, 200, 0])
    var target: SCSITarget? = disk
    var nexus = Nexus(id: 0, target: disk, reply: reply), sent = 0
    let line = SIMD16<UInt8>(repeating: 0xA5)
    let first = nexus.take(line, count: 8, for: &target)
    #expect(first == 8)
    target = nil
    while case let taken = nexus.take(line, count: 16, for: &target), taken > 0 { sent += taken }
    #expect(sent == 65_536 - 8)                 // the held bytes went, in the middle of a line
    #expect(nexus.phase == .status && nexus.status == 2)
}
