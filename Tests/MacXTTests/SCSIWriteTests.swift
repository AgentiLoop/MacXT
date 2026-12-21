import NCR53C90SCSI
import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// Runs `body` with a zero-filled temporary image of `blocks` 512-byte blocks.
private func withTemporaryDisk(blocks: Int, _ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-\(UUID().uuidString).img")
    #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
    defer { try? FileManager.default.removeItem(at: url) }
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(blocks * 512))
    try handle.close()
    try body(url)
}

private func pattern(_ count: Int, seed: Int = 0) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: ($0 + seed) * 13 + 5) }
}

private func sense(_ target: inout SCSITarget) -> [UInt8] {
    let data = target.execute([3, 0, 0, 0, 18, 0]).data
    return [data[2], data[12]]
}

@Test func scsiWritableDiskStoresBlocksInItsFile() throws {
    try withTemporaryDisk(blocks: 64) { url in
        var target = try SCSITarget(writableDisk: url)
        #expect(target.writable && target.blockSize == 512 && target.blockCount == 64)
        let inquiry = target.execute([0x12, 0, 0, 0, 36, 0]).data
        #expect(inquiry[0] == 0 && inquiry[1] == 0)
        #expect(String(decoding: inquiry[8..<32], as: UTF8.self) == "MacXT   HARD DISK       ")
        #expect(target.execute([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0]).data == Data([0, 0, 0, 63, 0, 0, 2, 0]))

        let write = target.execute([0x2A, 0, 0, 0, 0, 3, 0, 0, 2, 0])
        #expect(write.status == 0 && write.data.isEmpty && write.dataOut == 1024)
        var stored = target.write(pattern(512))
        #expect(stored)
        stored = target.write(pattern(512, seed: 512))
        #expect(stored)
        #expect(target.execute([0x28, 0, 0, 0, 0, 3, 0, 0, 2, 0]).data == Data(pattern(1024)))
        let file = try Data(contentsOf: url)
        #expect(file.count == 64 * 512)
        #expect(file[1536..<2560] == Data(pattern(1024)))
        #expect(file[0..<1536].allSatisfy { $0 == 0 } && file[2560...].allSatisfy { $0 == 0 })

        #expect(target.execute([0x0A, 0, 0, 63, 1, 0]).dataOut == 512) // WRITE(6), last block
        stored = target.write([UInt8](repeating: 0xEE, count: 512))
        #expect(stored)
        #expect(target.execute([0x08, 0, 0, 63, 1, 0]).data == Data(repeating: 0xEE, count: 512))
        #expect(target.execute([0x0A, 0, 0, 0, 0, 0]).dataOut == 256 * 512 || target.blockCount < 256)
        #expect(target.execute([0x2A, 0, 0, 0, 0, 0, 0, 0, 0, 0]).dataOut == 0) // zero blocks
        for cdb: [UInt8] in [[0x2A, 0, 0, 0, 0, 63, 0, 0, 2, 0], [0x2A, 0, 0, 0, 0, 64, 0, 0, 1, 0], [0x0A, 0, 0, 0, 0, 0]] {
            let reply = target.execute(cdb)
            #expect(reply.status == 2 && reply.dataOut == 0)
            #expect(sense(&target) == [5, 0x21])
        }
    }
}

// MODE SENSE and its pages, START/STOP UNIT and FORMAT UNIT.
@Test func scsiModeSenseStartStopAndFormat() throws {
    try withTemporaryDisk(blocks: 4096) { url in
        var target = try SCSITarget(writableDisk: url)
        let all = [UInt8](target.execute([0x1A, 0, 0x3F, 0, 255, 0]).data)
        #expect(all.count == 4 + 8 + 24 + 24 && Int(all[0]) == all.count - 1)
        #expect(Array(all[1..<4]) == [0, 0, 8])
        #expect(Array(all[4..<12]) == [0, 0, 0x10, 0, 0, 0, 2, 0]) // 4096 blocks of 512 bytes
        #expect(Array(all[12..<14]) == [3, 0x16] && Array(all[22..<28]) == [0, 64, 2, 0, 0, 1] && all[32] == 0x80)
        #expect(Array(all[36..<42]) == [4, 0x16, 0, 0, 16, 4]) // 16 cylinders, 4 heads
        let geometry = [UInt8](target.execute([0x1A, 0x08, 0x04, 0, 255, 0]).data) // no block descriptor
        #expect(geometry.count == 28 && Array(geometry[0..<6]) == [27, 0, 0, 0, 4, 0x16])
        #expect(target.execute([0x1A, 0, 0x83, 0, 6, 0]).data == Data([35, 0, 0, 8, 0, 0])) // default values, truncated
        #expect(target.execute([0x1A, 0, 0x03, 0, 0, 0]).data.isEmpty)
        #expect(target.execute([0x1A, 0, 0x43, 0, 14, 0]).data == Data([35, 0, 0, 8, 0, 0, 0x10, 0, 0, 0, 2, 0, 3, 0x16])) // nothing changeable
        for (cdb, code): ([UInt8], UInt8) in [([0x1A, 0, 0x01, 0, 255, 0], 0x24), ([0x1A, 0, 0xC3, 0, 255, 0], 0x39),
                                              ([0x1A, 0, 0x08, 0, 255, 0], 0x24), ([0x1A, 1, 0x03, 0, 255, 0], 0x24)] {
            #expect(target.execute(cdb).status == 2)
            #expect(sense(&target) == [5, code])
        }

        #expect(target.execute([0x1B, 1, 0, 0, 1, 0]).status == 0) // the NeXT ROM's start, immediate
        #expect(target.execute([0x1B, 0, 0, 0, 0, 0]).status == 0)
        #expect(target.execute([0x1B, 0, 0, 0, 2, 0]).status == 2) // eject
        #expect(sense(&target) == [5, 0x24])
        #expect(target.execute([0x04, 0, 0, 0, 0, 0]).status == 0)
        #expect(target.execute([0x04, 0x10, 0, 0, 0, 0]).status == 2) // defect list
        #expect(sense(&target) == [5, 0x24])
        #expect(target.execute([0x15, 0, 0, 0, 12, 0]).status == 2) // MODE SELECT
        #expect(sense(&target) == [5, 0x20])
    }
    var readOnly = try SCSITarget(image: Data(repeating: 0, count: 2048 * 3), medium: .cdROM)
    #expect(!readOnly.writable)
    // A CD-ROM has no write-protect bit in its header and none of a disk's pages.
    let header = [UInt8](readOnly.execute([0x1A, 0, 0x3F, 0, 255, 0]).data)
    #expect(header == [11, 0, 0, 8, 0, 0, 0, 3, 0, 0, 8, 0])
    #expect(readOnly.execute([0x1A, 0, 0x03, 0, 255, 0]).status == 2)
    #expect(sense(&readOnly) == [5, 0x24])
    #expect(readOnly.execute([0x1B, 0, 0, 0, 1, 0]).status == 0)
    #expect(readOnly.execute([0x04, 0, 0, 0, 0, 0]).status == 2)
    #expect(sense(&readOnly) == [7, 0x27])
    let stored = readOnly.write([UInt8](repeating: 0, count: 2048))
    #expect(!stored)
}

@Test func scsiWritableDiskValidation() throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-missing-\(UUID().uuidString).img")
    #expect(throws: SCSITarget.ImageError.self) { _ = try SCSITarget(writableDisk: missing) }
    for bytes in [0, 513] {
        try withTemporaryDisk(blocks: 1) { url in
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
            #expect(throws: SCSITarget.ImageError.self) { _ = try SCSITarget(writableDisk: url) }
        }
    }
}

/// A bus with a read-only image at SCSI ID 0 and a writable disk at ID 1.
private struct WriteHost {
    var bus: NeXTBus
    let base: UInt32
    let buffer: UInt32 = 0x0400_2000

    init(disk: URL, model: CPUModel = .m68040) throws {
        var rom = Data(repeating: 0, count: 128 * 1024)
        rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
        let source = try SCSITarget(image: Data(pattern(4096, seed: 99)), medium: .disk)
        bus = try NeXTBus(rom: rom, model: model, scsiTargets: [0: source, 1: SCSITarget(writableDisk: disk)])
        base = model == .m68040 ? 0x0211_4000 : 0x0201_4000
        try write(8, 7)
    }
    mutating func write(_ register: UInt32, _ value: UInt8) throws { try bus.writeByte(value, at: base + register) }
    mutating func read(_ register: UInt32) throws -> UInt8 { try bus.readByte(at: base + register) }
    mutating func select(_ id: UInt8, _ cdb: [UInt8]) throws {
        try write(4, id)
        try write(2, 0x80)
        for byte in cdb { try write(2, byte) }
        try write(3, 0x42)
    }
    /// Programs the DMA channel and starts a DMA transfer information command.
    mutating func transfer(count: Int, limit: Int, csr: UInt32, control: UInt8) throws {
        try bus.writeLong(0x0030_0000, at: 0x0200_0010) // reset and initialize
        try bus.writeLong(buffer, at: 0x0200_4210)
        try bus.writeLong(buffer + UInt32(limit), at: 0x0200_4014)
        try bus.writeLong(csr, at: 0x0200_0010)
        try write(0x20, control)
        try write(0, UInt8(truncatingIfNeeded: count))
        try write(1, UInt8(truncatingIfNeeded: count >> 8))
        try write(3, 0x90)
    }
    mutating func ticks(_ count: Int) throws { for _ in 0..<count { try bus.tick() } }
    mutating func bytes(_ count: Int) throws -> [UInt8] {
        try (0..<UInt32(count)).map { try bus.readByte(at: buffer + $0) }
    }
    mutating func complete(status: UInt8 = 0) throws {
        try write(3, 0x11)
        #expect(try read(5) == 8)
        #expect(try read(2) == status)
        #expect(try read(2) == 0)
        try write(3, 0x12)
        #expect(try read(5) == 0x20)
    }
}

// The controller's DMA read path and the channel that feeds it.
@Test(arguments: [CPUModel.m68040])
func scsiDMAWriteReachesTheDiskFile(model: CPUModel) throws {
    try withTemporaryDisk(blocks: 16) { url in
        var host = try WriteHost(disk: url, model: model)
        let data = pattern(1024, seed: 7)
        for (index, byte) in data.enumerated() { try host.bus.writeByte(byte, at: host.buffer + UInt32(index)) }
        try host.select(1, [0x2A, 0, 0, 0, 0, 2, 0, 0, 2, 0])
        #expect(try host.read(4) == 0x80) // interrupt, DATA OUT phase
        #expect(try host.read(5) == 0x18)
        try host.transfer(count: 1024, limit: 1024, csr: 0x0001_0000, control: 0x30)
        // A 16-byte burst every instruction: 64 of them carry the kilobyte.
        try host.ticks(1024 / 16 - 1)
        #expect(try host.read(4) & 0x80 == 0)
        try host.ticks(1)
        #expect(try host.read(4) == 0x93) // interrupt, count zero, STATUS phase
        #expect(try host.read(0) == 0 && host.read(1) == 0)
        #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 1024)
        #expect(try host.bus.longRead(at: 0x0200_0010) == 0x0800_0000) // complete, disabled
        #expect(try host.bus.longRead(at: 0x0200_7000) & 0x0400_1000 == 0x0400_1000)
        #expect(try host.read(5) == 0x10)
        try host.complete()
        let file = try Data(contentsOf: url)
        #expect(file[1024..<2048] == Data(data))
        #expect(file[..<1024].allSatisfy { $0 == 0 } && file[2048...].allSatisfy { $0 == 0 })

        // Read the blocks back through DATA IN DMA, then check that ID 0 is untouched.
        try host.select(1, [0x28, 0, 0, 0, 0, 2, 0, 0, 2, 0])
        #expect(try host.read(4) == 0x91 && host.read(5) == 0x18) // DATA IN; count-zero flag still latched
        for index in UInt32(0)..<1024 { try host.bus.writeByte(0, at: host.buffer + index) }
        try host.transfer(count: 1024, limit: 1024, csr: 0x0005_0000, control: 0x38)
        try host.ticks(65)
        #expect(try host.bytes(1024) == data)
        #expect(try host.read(5) == 0x10)
        try host.complete()
        try host.select(0, [0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0])
        #expect(try host.read(4) == 0x93 && host.read(5) == 0x18) // write protected: straight to STATUS
        try host.complete(status: 2)
        try host.select(0, [0x08, 0, 0, 0, 1, 0])
        #expect(try host.read(5) == 0x18)
        try host.transfer(count: 512, limit: 512, csr: 0x0005_0000, control: 0x38)
        try host.ticks(33)
        #expect(try host.bytes(512) == pattern(512, seed: 99))
        #expect(try host.read(5) == 0x10)
        try host.complete()
        // No device at ID 2, and the initiator cannot select its own ID.
        for id: UInt8 in [2, 7] {
            try host.select(id, [0, 0, 0, 0, 0, 0])
            #expect(try host.read(5) == 0x20)
            try host.write(3, 1)
        }
    }
}
// Adapted from MacXT2's writesSpanMultipleDMACommands, using 129 real disk
// blocks and the board DMA path rather than an arbitrary-length mock target.
@Test func scsiDMAWriteSpansZeroCountBoundary() throws {
    try withTemporaryDisk(blocks: 132) { url in
        var host = try WriteHost(disk: url)
        let boundary = 65_536, total = 129 * 512
        // Include high address bits so repeated/reordered blocks cannot look identical.
        let data = (0..<total).map { UInt8(truncatingIfNeeded: $0 * 13 + $0 / 256 + $0 / 65_536 * 71) }
        for (index, byte) in data.enumerated() { try host.bus.writeByte(byte, at: host.buffer + UInt32(index)) }
        try host.select(1, [0x2A, 0, 0, 0, 0, 1, 0, 0, 129, 0])
        #expect(try host.read(4) == 0x80 && host.read(5) == 0x18)
        try host.transfer(count: 0, limit: boundary, csr: 0x0001_0000, control: 0x30)
        #expect(try host.read(0) == 0 && host.read(1) == 0)
        #expect(try host.read(4) == 0) // zero register value is not terminal count yet
        try host.ticks(32_768 / 16)
        #expect(try host.read(0) == 0 && host.read(1) == 0x80)
        #expect(try host.read(4) == 0)
        #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 32_768)
        try host.ticks(32_768 / 16)
        #expect(try host.read(0) == 0 && host.read(1) == 0)
        #expect(try host.read(4) == 0x90) // terminal count, still DATA OUT
        #expect(try host.read(5) == 0x10)
        #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + UInt32(boundary))
        #expect(try host.bus.longRead(at: 0x0200_0010) == 0x0800_0000)
        var expected = Data(count: 132 * 512)
        expected.replaceSubrange(512..<(512 + boundary), with: data.prefix(boundary))
        #expect(try Data(contentsOf: url) == expected)
        try host.ticks(4)
        #expect(try host.read(4) == 0x10 && host.read(5) == 0)
        #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + UInt32(boundary))

        // Rearm only the DMA channel; keep the same SCSI command and target position.
        try host.bus.writeLong(0x0030_0000, at: 0x0200_0010)
        try host.bus.writeLong(host.buffer + UInt32(boundary), at: 0x0200_4210)
        try host.bus.writeLong(host.buffer + UInt32(total), at: 0x0200_4014)
        try host.bus.writeLong(0x0001_0000, at: 0x0200_0010)
        try host.write(0, 0)
        try host.write(1, 2)
        try host.write(3, 0x90)
        #expect(try host.read(4) == 0)
        try host.ticks(256 / 16)
        #expect(try host.read(0) == 0 && host.read(1) == 1)
        #expect(try host.read(4) == 0 && host.read(5) == 0)
        #expect(try Data(contentsOf: url) == expected) // partial block not committed
        try host.ticks(256 / 16)
        #expect(try host.read(4) == 0x93 && host.read(5) == 0x10)
        #expect(try host.read(0) == 0 && host.read(1) == 0)
        #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + UInt32(total))
        #expect(try host.bus.longRead(at: 0x0200_0010) == 0x0800_0000)
        try host.complete()
        expected.replaceSubrange((512 + boundary)..<(512 + total), with: data.suffix(512))
        #expect(try Data(contentsOf: url) == expected) // includes untouched surrounding blocks
        try host.ticks(4)
        #expect(try host.read(5) == 0)
        #expect(try Data(contentsOf: url) == expected)
    }
}



@Test func scsiWriteShortCountPadAndDMAMode() throws {
    try withTemporaryDisk(blocks: 16) { url in
        var host = try WriteHost(disk: url)
        let data = pattern(512, seed: 31)
        for (index, byte) in data.enumerated() { try host.bus.writeByte(byte, at: host.buffer + UInt32(index)) }
        // The count ends after one of two blocks: the target still wants DATA OUT.
        try host.select(1, [0x0A, 0, 0, 4, 2, 0])
        #expect(try host.read(5) == 0x18)
        try host.transfer(count: 512, limit: 512, csr: 0x0001_0000, control: 0x30)
        try host.ticks(32)
        #expect(try host.read(4) == 0x90)
        #expect(try host.read(5) == 0x10)
        // Transfer pad sends zeros for the rest without touching DMA memory.
        try host.write(0, 0)
        try host.write(1, 2)
        try host.write(3, 0x98)
        #expect(try host.read(4) == 0x93 && host.read(5) == 0x10)
        try host.complete()
        var file = try Data(contentsOf: url)
        #expect(file[2048..<2560] == Data(data) && file[2560..<3072].allSatisfy { $0 == 0 })

        // With the board's DMA mode off a DMA transfer waits; switched on, it runs.
        try host.select(1, [0x2A, 0, 0, 0, 0, 9, 0, 0, 1, 0])
        #expect(try host.read(5) == 0x18)
        try host.transfer(count: 512, limit: 512, csr: 0x0001_0000, control: 0x20)
        try host.ticks(8)
        #expect(try host.read(4) == 0x00 && host.bus.longRead(at: 0x0200_4010) == host.buffer)
        try host.write(0x20, 0x30)
        try host.ticks(34)
        #expect(try host.read(4) == 0x93 && host.read(5) == 0x10)
        try host.complete()
        file = try Data(contentsOf: url)
        #expect(file[4608..<5120] == Data(data))

        // Transfer information without the DMA bit is not modeled for DATA OUT.
        try host.select(1, [0x0A, 0, 0, 0, 1, 0])
        #expect(try host.read(5) == 0x18)
        #expect(throws: ESP.Unsupported.self) { try host.write(3, 0x10) }
    }
}
