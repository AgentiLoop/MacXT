import Foundation
import PVBlock
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func pvImage(_ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-pv-\(UUID().uuidString).img")
    try Data(repeating: 0, count: 131072).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

@Test func pvBlockBusReadWriteFlushAndReset() throws {
    try pvImage { url in
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536))
        bus.pvBlock = try PVBlockDevice(url: url)
        let base = PVBlockDevice.base, ram = NeXTBus.ramBase
        #expect(try bus.longRead(at: base) == PVBlockDevice.magic)
        #expect(try bus.readByte(at: base) == 0x4D)
        #expect(try bus.longRead(at: base + 4) == 1)
        #expect(try bus.longRead(at: base + 8) == 256)
        for i in 0..<65536 { bus.ram[i] = UInt8(truncatingIfNeeded: i ^ (i >> 9)) }
        let expected = Data(bus.ram.prefix(65536))
        try bus.writeLong(64, at: base + 24)
        try bus.writeLong(ram, at: base + 28)
        try bus.writeLong(65536, at: base + 32)
        try bus.writeLong(2, at: base + 36)
        #expect(try bus.longRead(at: base + 40) == 0)
        #expect(try bus.longRead(at: base + 44) == 65536)
        try bus.writeLong(3, at: base + 36)
        #expect(bus.pvBlock?.flushes == 1)
        #expect(try Data(contentsOf: url).subdata(in: 32768..<98304) == expected)
        try bus.writeLong(ram + 65536, at: base + 28)
        let before = bus.memoryWrites
        try bus.writeLong(1, at: base + 36)
        #expect(Data(bus.ram[65536..<131072]) == expected)
        #expect(bus.memoryWrites == before + 1)
        #expect(bus.pvBlock?.readBytes == 65536 && bus.pvBlock?.writeBytes == 65536)
        bus.resetDevices()
        #expect(try bus.longRead(at: base + 32) == 0)
        #expect(try bus.longRead(at: base + 44) == 0)
        bus.pvBlock = nil
        let reopened = try PVBlockDevice(url: url)
        #expect(reopened.sectors == 256)
    }
}

// What comes off the PV disk passes through the guest patches as SCSI reads do: here the
// graphical-boot string table fix (GuestPatches' StringTableFix). The image keeps its bytes.
@Test func pvBlockReadsThroughTheBusGetTheGuestPatches() throws {
    try pvImage { url in
        let faulty: [UInt8] = [0x60, 0x10, 0x2F, 0x2E, 0xFF, 0xFC, 0x2F, 0x2E, 0xFF, 0xF8,
                               0x61, 0xFF, 0x00, 0x02, 0x24, 0xC4, 0x50, 0x4F, 0x72, 0x3B]
        let fixed: [UInt8] = [0x60, 0x10, 0x2F, 0x2E, 0xFF, 0xFC, 0x61, 0xFF, 0xFF, 0xFF, 0x0A, 0xA6,
                              0x2D, 0x40, 0xFF, 0xF8, 0x58, 0x4F, 0x72, 0x3B]
        var image = Data(repeating: 0, count: 131072)
        image.replaceSubrange(1000..<1020, with: faulty)
        try image.write(to: url)
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536))
        bus.pvBlock = try PVBlockDevice(url: url)
        let base = PVBlockDevice.base
        try bus.writeLong(1, at: base + 24)
        try bus.writeLong(NeXTBus.ramBase + 0x2000, at: base + 28)
        try bus.writeLong(1024, at: base + 32)
        try bus.writeLong(1, at: base + 36)
        #expect(bus.pvBlock?.status == .ok && bus.pvBlock?.completed == 1024)
        #expect(Array(bus.ram[0x2000 + 488..<0x2000 + 508]) == fixed)
        #expect(bus.ram[0x2000..<0x2000 + 488].allSatisfy { $0 == 0 } && bus.ram[0x2000 + 508..<0x2400].allSatisfy { $0 == 0 })
        // A device put in place of another gets the patches too.
        bus.pvBlock = nil
        bus.pvBlock = try PVBlockDevice(url: url)
        try bus.writeLong(1, at: base + 24)
        try bus.writeLong(NeXTBus.ramBase + 0x4000, at: base + 28)
        try bus.writeLong(512, at: base + 32)
        try bus.writeLong(1, at: base + 36)
        #expect(Array(bus.ram[0x4000 + 488..<0x4000 + 508]) == fixed)
        #expect(try Data(contentsOf: url) == image)
    }
}
