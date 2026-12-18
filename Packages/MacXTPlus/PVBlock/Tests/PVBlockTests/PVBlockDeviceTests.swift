import Foundation
import Testing
import PVBlock

private func pvImage(_ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-pv-\(UUID().uuidString).img")
    try Data(repeating: 0, count: 131072).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

@Test func pvBlockDescribesItselfAndForgetsATransferOnReset() throws {
    try pvImage { url in
        let disk = try PVBlockDevice(url: url)
        #expect(PVBlockDevice.base == 0x4000_0000 && PVBlockDevice.registerBytes == 64)
        #expect((0..<6).map { disk.readRegister(UInt32($0) * 4) } == [0x4D58_4244, 1, 256, 512, 65536, 1])
        var ram = [UInt8](repeating: 0x5A, count: 2048)
        disk.writeRegister(7, at: 24, ram: &ram, ramBase: 0x0400_0000)
        disk.writeRegister(0x0400_0400, at: 28, ram: &ram, ramBase: 0x0400_0000)
        disk.writeRegister(1024, at: 32, ram: &ram, ramBase: 0x0400_0000)
        disk.writeRegister(2, at: 36, ram: &ram, ramBase: 0x0400_0000)
        #expect([24, 28, 32, 36, 40, 44, 48, 52, 56, 60].map { disk.readRegister($0) }
                == [7, 0x0400_0400, 1024, 0, 0, 1024, 0, 2, 0, 0])
        disk.writeRegister(3, at: 36, ram: &ram, ramBase: 0x0400_0000)
        #expect(disk.flushes == 1 && disk.readRegister(56) == 1 && disk.completed == 0)
        disk.reset()
        // The transfer registers and the last result go; the counters stay.
        #expect([24, 28, 32, 40, 44, 52, 56].map { disk.readRegister($0) } == [0, 0, 0, 0, 0, 2, 1])
        #expect(try Data(contentsOf: url).subdata(in: 3584..<4608) == Data(repeating: 0x5A, count: 1024))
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

// What the machine hangs its guest patches on: every completed read, where it lies in guest
// memory, and nothing else.
@Test func pvBlockReadsPassThroughTheTransform() throws {
    try pvImage { url in
        try Data((0..<131_072).map { UInt8(truncatingIfNeeded: $0 / 512) }).write(to: url)
        let disk = try PVBlockDevice(url: url)
        var seen: [Int] = []
        disk.transformRead = { bytes in
            seen.append(bytes.count)
            for index in bytes.indices { bytes[index] ^= 0xFF }
        }
        var ram = [UInt8](repeating: 0xA5, count: 4096)
        func transfer(_ command: UInt32, lba: UInt32, offset: UInt32, count: UInt32) {
            disk.writeRegister(lba, at: 24, ram: &ram, ramBase: 0x0400_0000)
            disk.writeRegister(0x0400_0000 + offset, at: 28, ram: &ram, ramBase: 0x0400_0000)
            disk.writeRegister(count, at: 32, ram: &ram, ramBase: 0x0400_0000)
            disk.writeRegister(command, at: 36, ram: &ram, ramBase: 0x0400_0000)
        }
        transfer(1, lba: 3, offset: 1000, count: 1024)
        #expect(seen == [1024])
        #expect(Array(ram[1000..<2024]) == [UInt8](repeating: ~3, count: 512) + [UInt8](repeating: ~4, count: 512))
        #expect(ram[..<1000].allSatisfy { $0 == 0xA5 } && ram[2024...].allSatisfy { $0 == 0xA5 })
        // Writes, flushes and refused reads are not reads: the transform is not asked.
        transfer(2, lba: 9, offset: 0, count: 512)
        transfer(3, lba: 0, offset: 0, count: 0)
        transfer(1, lba: 256, offset: 0, count: 512)
        transfer(1, lba: 0, offset: 4000, count: 512)
        #expect(seen == [1024] && disk.status == .invalidRange)
        // The image holds what the guest wrote, not what the transform made of a read.
        let image = try Data(contentsOf: url)
        #expect(image.subdata(in: 1536..<2560) == Data([UInt8](repeating: 3, count: 512) + [UInt8](repeating: 4, count: 512)))
        #expect(image.subdata(in: 4608..<5120) == Data(repeating: 0xA5, count: 512))
        // A read cut short by the end of the file hands over only what arrived.
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 700)
        try file.close()
        transfer(1, lba: 0, offset: 0, count: 1024)
        #expect(seen == [1024, 700] && disk.status == .ioError && disk.completed == 700)
        disk.transformRead = nil
        transfer(1, lba: 0, offset: 0, count: 512)
        #expect(seen == [1024, 700] && Array(ram[..<512]) == [UInt8](repeating: 0, count: 512))
    }
}
