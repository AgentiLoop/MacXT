import NCR53C90SCSI
import NeXTDMA
import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private struct DMAHost {
    var bus: NeXTBus
    let base: UInt32
    let buffer: UInt32 = 0x0400_1000

    init(target: SCSITarget, model: CPUModel = .m68040) throws {
        var rom = Data(repeating: 0, count: 128 * 1024)
        rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
        bus = try NeXTBus(rom: rom, model: model, scsiTargets: [0: target])
        base = model == .m68040 ? 0x0211_4000 : 0x0201_4000
        try write(8, 7)
        try bus.writeLong(0x0400_1000, at: 0x0200_7800)
    }
    mutating func write(_ register: UInt32, _ value: UInt8) throws {
        try bus.writeByte(value, at: base + register)
    }
    mutating func read(_ register: UInt32) throws -> UInt8 { try bus.readByte(at: base + register) }
    mutating func select(_ cdb: [UInt8]) throws {
        try write(4, 0)
        try write(2, 0x80)
        for byte in cdb { try write(2, byte) }
        try write(3, 0x42)
        #expect(try read(5) == 0x18)
    }
    mutating func configure(count: Int, limit: Int, offset: Int = 0, csr: UInt32 = 0x0005_0000,
                            control: UInt8 = 0x38) throws {
        try bus.writeLong(0x0030_0000, at: 0x0200_0010) // reset and initialize
        try bus.writeLong(buffer + UInt32(offset), at: 0x0200_4210)
        try bus.writeLong(buffer + UInt32(limit), at: 0x0200_4014)
        try bus.writeLong(csr, at: 0x0200_0010)
        try write(0x20, control)
        try write(0, UInt8(truncatingIfNeeded: count))
        try write(1, UInt8(truncatingIfNeeded: count >> 8))
        try write(3, 0x90)
    }
    mutating func ticks(_ count: Int) throws { for _ in 0..<count { try bus.tick() } }
    mutating func bytes(_ count: Int, offset: Int = 0) throws -> Data {
        var data = Data()
        for index in offset..<offset + count { data.append(try bus.readByte(at: buffer + UInt32(index))) }
        return data
    }
    mutating func complete() throws {
        #expect(try read(5) == 0x10)
        try write(3, 0x11)
        #expect(try read(5) == 8)
        try ticks(1) // status/message must not enter DMA staging
        #expect(try read(2) == 0)
        #expect(try read(2) == 0)
        try write(3, 0x12)
        #expect(try read(5) == 0x20)
    }
}

private func dmaTarget(_ count: Int = 512) throws -> SCSITarget {
    try SCSITarget(image: Data((0..<count).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }), medium: .disk)
}

@Test(arguments: CPUModel.allCases)
func scsiDMATransferPadDiscardsTail(model: CPUModel) throws {
    var host = try DMAHost(target: dmaTarget(7680), model: model)
    try host.select([0x28, 0, 0, 0, 0, 0, 0, 0, 15, 0])
    try host.configure(count: 7240, limit: 7680)
    try host.ticks(453)
    #expect(try host.read(4) == 0x91) // count exhausted, target still has DATA IN
    #expect(try host.read(5) == 0x10)
    // Flush the eight staged bytes, then ensure pad never feeds the enabled DMA.
    try host.write(0x20, 0x3C)
    try host.ticks(1)
    try host.write(0x20, 0x3C)
    try host.ticks(1)
    let next = try host.bus.longRead(at: 0x0200_4010)
    #expect(next == host.buffer + 7240)
    for offset: UInt32 in 7240..<7680 { try host.bus.writeByte(0xA5, at: host.buffer + offset) }
    for expected in [UInt8(0x91), UInt8(0x83)] {
        try host.write(0, 0)
        try host.write(1, 1)
        try host.write(3, 0x98)
        try host.ticks(1)
        #expect(try host.read(4) == expected)
        #expect(try host.read(7) == 0)
        #expect(try host.bus.longRead(at: 0x0200_4010) == next)
        if expected == 0x91 { #expect(try host.read(5) == 0x10) }
    }
    #expect(try host.read(0) == 72 && host.read(1) == 0)
    #expect(try host.bytes(7240) == Data((0..<7240).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }))
    #expect(try host.bytes(440, offset: 7240) == Data(repeating: 0xA5, count: 440))
    try host.complete()
}

@Test func scsiTransferPadZeroCountAndInvalidPhase() throws {
    var host = try DMAHost(target: dmaTarget(65536))
    try host.select([8, 0, 0, 0, 128, 0])
    try host.write(0x20, 0x20)
    try host.write(0, 0)
    try host.write(1, 0)
    try host.write(3, 0x98) // zero encodes 65,536, and does not require board DMA mode
    #expect(try host.read(4) == 0x93)
    #expect(try host.read(0) == 0 && host.read(1) == 0)
    #expect(try host.read(7) == 0)
    try host.complete()
    try host.write(3, 0x98) // disconnected
    #expect(try host.read(5) == 0x40)
    try host.select([0, 0, 0, 0, 0, 0]) // connected, but STATUS not DATA IN
    #expect(throws: ESP.Unsupported.self) { try host.write(3, 0x98) }
    try host.write(3, 2)
    try host.write(3, 0)
    #expect(try host.read(0) == 0 && host.read(1) == 0)
    #expect(try host.read(4) & 0x90 == 0)
}

@Test(arguments: CPUModel.allCases)
func scsiDMAReadAndInterrupts(model: CPUModel) throws {
    var host = try DMAHost(target: dmaTarget(), model: model)
    try host.select([8, 0, 0, 0, 1, 0])
    try host.configure(count: 512, limit: 512)
    // One 16-byte burst every instruction: 32 bursts carry the block.
    let burst = 16
    try host.ticks(512 / burst - 1)
    #expect(try host.read(4) & 0x80 == 0)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + UInt32(512 - burst))
    try host.ticks(1)
    #expect(try host.bytes(512) == Data((0..<512).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }))
    #expect(try host.read(4) == 0x93)
    #expect(try host.read(0) == 0 && host.read(1) == 0)
    #expect(try host.bus.longRead(at: 0x0200_0010) == 0x0C00_0000)   // COMPLETE, READ
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 512)
    #expect(host.bus.interruptLevel == 6)
    try host.complete()
    #expect(host.bus.interruptLevel == 6) // ESP acknowledge does not acknowledge DMA
    try host.bus.writeLong(0x0010_0000, at: 0x0200_0010)
    #expect(host.bus.interruptLevel == 0)
}

@Test func scsiDMAResidualFlushAndEarlyPhase() throws {
    var host = try DMAHost(target: dmaTarget())
    try host.select([0x12, 0, 0, 0, 36, 0])
    try host.configure(count: 80, limit: 80)
    try host.ticks(3)
    #expect(try host.read(4) == 0x83) // phase changed with residual count, no TC
    #expect(try host.read(0) == 44)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 32)
    try host.write(0x20, 0x3C)
    try host.ticks(1)
    #expect(try host.bytes(4, offset: 32) == Data("0001".utf8))
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 36)
    // With nothing left to write the other flushes do nothing, and the channel goes on.
    for offset: UInt32 in 36..<80 { try host.bus.writeByte(0xA5, at: host.buffer + offset) }
    for _ in 0..<11 { try host.write(0x20, 0x3C); try host.ticks(1) }
    #expect(try host.bus.longRead(at: 0x0200_0010) == 0x0500_0000)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 36)
    #expect(try host.bytes(44, offset: 36) == Data(repeating: 0xA5, count: 44))
    try host.complete()
}

@Test func scsiDMAPartialCountAndCountZero() throws {
    var host = try DMAHost(target: dmaTarget(65536))
    try host.select([8, 0, 0, 0, 128, 0])
    try host.configure(count: 0, limit: 65536)
    try host.ticks(4096)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 65536)
    #expect(try host.read(4) == 0x93)
    try host.complete()
    try host.select([8, 0, 0, 0, 1, 0])
    try host.configure(count: 7, limit: 16)
    try host.ticks(1)
    #expect(try host.read(4) == 0x91) // TC while still DATA IN
    try host.write(0x20, 0x3C); try host.ticks(1)
    try host.write(0x20, 0x3C); try host.ticks(1)
    #expect(try host.bytes(7) == Data([3, 10, 17, 24, 31, 38, 45]))
    #expect(try host.read(5) == 0x10)
    try host.write(3, 0x10)
    #expect(try host.read(5) == 0x10)
    #expect(try host.read(2) == 52) // padding never consumed a target byte
}

@Test func scsiDMAGatesChainingAndReset() throws {
    var host = try DMAHost(target: dmaTarget())
    try host.select([8, 0, 0, 0, 1, 0])
    try host.configure(count: 32, limit: 16, csr: 0x0001_0000)
    try host.ticks(1)
    #expect(try host.read(0) == 32) // wrong controller direction
    try host.bus.writeLong(host.buffer + 32, at: 0x0200_4018)
    try host.bus.writeLong(host.buffer + 48, at: 0x0200_401C)
    try host.bus.writeLong(0x0007_0000, at: 0x0200_0010)
    try host.ticks(2)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 48)
    #expect(try host.bytes(16, offset: 32) == Data((16..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }))
    #expect(try host.read(5) == 0x10)
    try host.write(3, 3)
    #expect(try host.read(5) == 0x80)
    host.bus.resetDevices()
    #expect(try host.bus.longRead(at: 0x0200_0010) == 0)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 48) // pointers retained
}

@Test func scsiDMAWaitsForTheBoardsDMAMode() throws {
    var host = try DMAHost(target: dmaTarget())
    try host.select([0x12, 0, 0, 0, 8, 0])
    try host.configure(count: 20, limit: 16, control: 0x20)
    try host.ticks(4)
    // The command is given and the board does not let the chip's requests through: nothing moves.
    #expect(try host.read(4) == 0x01 && host.read(3) == 0x90 && host.read(7) == 0)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer)
    try host.write(0x20, 0x38)
    try host.ticks(1)
    #expect(try host.read(4) == 0x83) // the target had 8 bytes of the 20: status phase, no terminal count
    #expect(try host.read(3) == 0 && host.read(0) == 12)
    // The 8 bytes are short of a burst: the board's flush bit puts them in memory.
    try host.write(0x20, 0x3C); try host.ticks(1)
    try host.write(0x20, 0x3C); try host.ticks(1)
    #expect(try host.bytes(8) == Data([0, 0, 2, 2, 31, 0, 0, 0]))
    try host.complete()
}

@Test func scsiDMAAlignmentAndBusException() throws {
    var host = try DMAHost(target: dmaTarget())
    try host.select([8, 0, 0, 0, 1, 0])
    try host.configure(count: 12, limit: 16, offset: 4)
    try host.ticks(1)
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 16)
    #expect(try host.bytes(12, offset: 4) == Data((0..<12).map { UInt8($0 * 7 + 3) }))
    #expect(try host.read(5) == 0x10)
    // A buffer that lies on no boundary is moved like any other.
    try host.configure(count: 15, limit: 16, offset: 1)
    try host.ticks(1)
    #expect(try host.bytes(15, offset: 1) == Data((12..<27).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }))
    #expect(try host.read(5) == 0x10)
    try host.configure(count: 16, limit: 16)
    try host.bus.writeLong(0x0800_0000, at: 0x0200_4210) // outside RAM
    try host.bus.writeLong(0x0800_0010, at: 0x0200_4014)
    try host.ticks(1)
    #expect(try host.bus.longRead(at: 0x0200_0010) == 0x1C00_0000)
    #expect(try host.bus.longRead(at: 0x0200_7000) & 0x0400_0000 != 0)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"] != nil))
func scsiDMASuppliedMediaReadback() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"]))
    for name in ["user.iso", "developer.iso"] {
        let url = folder.appendingPathComponent(name)
        let target = try SCSITarget(url: url, medium: .cdROM)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var host = try DMAHost(target: target)
        for lba in [0, 16, target.blockCount - 1] {
            let address = (0..<4).reversed().map { UInt8(truncatingIfNeeded: lba >> ($0 * 8)) }
            try host.select([0x28, 0] + address + [0, 0, 1, 0])
            try host.configure(count: 2048, limit: 2048)
            try host.ticks(128)
            try file.seek(toOffset: UInt64(lba * 2048))
            #expect(try host.bytes(2048) == file.readData(ofLength: 2048))
            try host.complete()
        }
    }
}