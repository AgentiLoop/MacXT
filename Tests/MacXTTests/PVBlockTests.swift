import Foundation
import Testing
@testable import MacXTCore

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

@Test func pvBlockRejectsInvalidTransfersWithoutChangingDiskOrRAM() throws {
    try pvImage { url in
        let disk = try PVBlockDevice(url: url)
        var ram = [UInt8](repeating: 0xA5, count: 65536)
        for (lba, address, count) in [(UInt32.max, UInt32(0x04000000), UInt32(512)),
                                     (255, 0x04000000, 1024), (0, 0x03FFFFFF, 512),
                                     (0, 0x04010000, 512), (0, UInt32.max, 512),
                                     (0, 0x04000000, 0), (0, 0x04000000, 513),
                                     (0, 0x04000000, 66048)] {
            disk.writeRegister(lba, at: 24, ram: &ram, ramBase: 0x04000000)
            disk.writeRegister(address, at: 28, ram: &ram, ramBase: 0x04000000)
            disk.writeRegister(count, at: 32, ram: &ram, ramBase: 0x04000000)
            for command: UInt32 in [1, 2] {
                disk.writeRegister(command, at: 36, ram: &ram, ramBase: 0x04000000)
                #expect(disk.status == .invalidRange && disk.completed == 0)
            }
        }
        disk.writeRegister(99, at: 36, ram: &ram, ramBase: 0x04000000)
        #expect(disk.status == .invalidCommand)
        #expect(ram.allSatisfy { $0 == 0xA5 })
        #expect(try Data(contentsOf: url) == Data(repeating: 0, count: 131072))
        #expect(throws: (any Error).self) { try PVBlockDevice(url: url) }
    }
}

@Test func pvBlockReadOnlyAndImageValidation() throws {
    try pvImage { url in
        do {
            let disk = try PVBlockDevice(url: url, writable: false)
            var ram = [UInt8](repeating: 0, count: 512)
            disk.writeRegister(2, at: 36, ram: &ram, ramBase: 0x04000000)
            #expect(disk.status == .readOnly)
            #expect(disk.readRegister(20) == 0)
            #expect(throws: (any Error).self) { try PVBlockDevice(url: url) }
        }
        try Data(repeating: 0, count: 513).write(to: url)
        #expect(throws: (any Error).self) { try PVBlockDevice(url: url) }
        #expect(throws: (any Error).self) { try PVBlockDevice(url: URL(fileURLWithPath: "/dev/null")) }
    }
}
