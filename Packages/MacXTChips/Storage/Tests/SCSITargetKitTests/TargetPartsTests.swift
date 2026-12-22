import EmulatorMedia
import Foundation
import Testing
@testable import SCSITargetKit

private func bigEndian(_ value: Int, _ count: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.append(bigEndian: value, bytes: count)
    return bytes
}

/// Every bit of bytes 1 to 8 of every command: refused as reserved just where SCSI-2's tables, or
/// what is not offered here, say so. The masks are written out a byte at a time.
@Test func reservedBitsAreTheStandardsForEveryCommand() throws {
    let masks: [(UInt8, [UInt8])] = [
        (0x00, [0x1F, 0xFF, 0xFF, 0xFF]), (0x03, [0x1F, 0xFF, 0xFF, 0]), (0x04, [0x1F, 0, 0, 0]),
        (0x08, [0, 0, 0, 0]), (0x0A, [0, 0, 0, 0]), (0x12, [0x1F, 0xFF, 0xFF, 0]),
        (0x1A, [0x17, 0, 0xFF, 0]), (0x1B, [0x1E, 0xFF, 0xFF, 0xFC]),
        (0x25, [0x1F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]),
        (0x28, [0x1F, 0, 0, 0, 0, 0xFF, 0, 0]), (0x2A, [0x1F, 0, 0, 0, 0, 0xFF, 0, 0])
    ]
    for (code, mask) in masks {
        for index in mask.indices {
            for bit in 0..<8 {
                var bytes = [code] + [UInt8](repeating: 0, count: mask.count + 1)
                bytes[index + 1] = 1 << bit
                let command = try CommandBlock(bytes)
                #expect(command[index + 1] == 1 << bit)
                let refused = (try? command.requireReservedBitsClear()) == nil
                #expect(refused == (mask[index] & 1 << bit != 0))
            }
        }
    }
}

@Test func commandsAreCutToTheirGroupsLength() throws {
    let known = (0...255).filter { code in
        [6, 10].contains { (try? CommandBlock([UInt8(code)] + [UInt8](repeating: 0, count: $0 - 1))) != nil }
    }
    #expect(known == [0, 3, 4, 8, 0x0A, 0x12, 0x1A, 0x1B, 0x25, 0x28, 0x2A])
    #expect(throws: Sense.invalidField) { try CommandBlock([]) }
    #expect(throws: Sense.unknownCommand) { try CommandBlock([0xFF]) }
    #expect(throws: Sense.invalidField) { try CommandBlock([0x28, 0, 0, 0, 0, 0]) }
    #expect(throws: Sense.invalidField) { try CommandBlock([0, 0, 0, 0, 0, 1]) }
    let short = try CommandBlock([8, 0xFF, 0xFE, 0xFD, 0, 0]).extent, long = try CommandBlock([0x28, 0, 0xFE, 0xDC, 0xBA, 0x98, 0, 0x12, 0x34, 0]).extent
    #expect(short == (0x1F_FEFD, 256) && long == (0xFEDC_BA98, 0x1234))
}

/// The label's entry for partition h is in the second block: a root moved by writing that block
/// alone is found again.
@Test func theRootClockLooksAgainAfterAWriteAnywhereInTheLabel() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var image = Data(count: 200 * 512)
    image.replaceSubrange(0..<4, with: "dlV3".utf8)
    image.replaceSubrange(92..<96, with: bigEndian(512, 4))
    image[188] = UInt8(ascii: "h")
    for base in [0, 100] { image.replaceSubrange((base * 512 + 8192 + 1372)..<(base * 512 + 8192 + 1376), with: bigEndian(0x11954, 4)) }
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var disk = try SCSITarget(writableDisk: url)
    disk.clockTime = 1_000_000_000
    func time(_ base: Int) -> [UInt8] {
        let block = UInt8(base + 16)
        return Array(disk.execute([8, 0, 0, block, 3, 0]).data[32..<36])
    }
    let recent = bigEndian(1_000_000_000 - 60, 4), stored: [UInt8] = [0, 0, 0, 0]
    #expect(time(0) == recent && time(100) == stored)
    #expect(disk.execute([10, 0, 0, 1, 1, 0]).dataOut == 512)
    let written = disk.write(bigEndian(100, 4) + [UInt8](repeating: 0, count: 508))
    #expect(written)
    #expect(time(0) == stored && time(100) == recent)
}
