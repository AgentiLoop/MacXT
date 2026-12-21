import Foundation
import PVBlock
import Testing
@testable import MacXTMachine

@Suite(.serialized) struct BankedPVBlockTests {
    private func image(_ body: (URL, Data) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-banked-pv-\(UUID().uuidString).img")
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url, bytes)
    }

    private func transfer(_ bus: inout NeXTBus, command: UInt32, address: UInt32,
                          length: UInt32 = 512, sector: UInt32 = 0) throws {
        try bus.writeLong(sector, at: PVBlockDevice.base + 24)
        try bus.writeLong(address, at: PVBlockDevice.base + 28)
        try bus.writeLong(length, at: PVBlockDevice.base + 32)
        try bus.writeLong(command, at: PVBlockDevice.base + 36)
    }

    @Test(arguments: MachineType.allCases)
    func mirrorsAndPopulatedBoundaries(board: MachineType) throws {
        try image { url, bytes in
            let small = board.isTurbo || board.isColor ? 2 : 1
            var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), machine: board,
                                 ramBankMegabytes: [small, small, 0, small])
            let disk = try PVBlockDevice(url: url)
            bus.pvBlock = disk
            let mirror = UInt32(small << 20), window = UInt32(bus.ramBanks.windowBytes)
            let base = NeXTBus.ramBase
            // Inside an alias, across a mirror, and across two populated bank windows.
            for address in [base + mirror + 0x1F80, base + mirror - 128, base + window - 128] {
                let snapshot = bus.ramBytes
                let first = try #require(bus.ramBanks.index(offset: Int(address - base)))
                let last = try #require(bus.ramBanks.index(offset: Int(address + 511 - base)))
                let version = bus.codeVersion(at: address)
                let lastVersion = bus.codeVersion(at: address + 511)
                let stores = bus.memoryWrites
                try transfer(&bus, command: 1, address: address)
                #expect(disk.status == .ok && disk.completed == 512)
                #expect(disk.address == address)
                #expect(bus.memoryWrites == stores + 1 && bus.ramEpoch == 0)
                #expect(bus.codeVersion(at: address) != version)
                #expect(bus.codeVersion(at: address + 511) != lastVersion)
                #expect(bus.codeVersion(at: base + UInt32(first)) == bus.codeVersion(at: address))
                #expect(bus.codeVersion(at: base + UInt32(last)) == bus.codeVersion(at: address + 511))
                for offset in 0..<512 {
                    #expect(try bus.readByte(at: address + UInt32(offset)) == bytes[offset])
                }
                #expect(snapshot[first + 1] == (address == base + window - 128 ? bytes[1] : 0))
                if Int(address - base) != first {
                    #expect(bus.ramBytes[Int(address - base) + 1] == 0)
                    #expect(bus.ramPages[Int(address - base) >> 12] == 0)
                }
                try transfer(&bus, command: 2, address: address, sector: 2)
                #expect(disk.status == .ok && disk.completed == 512)
                #expect(try Data(contentsOf: url).subdata(in: 1024..<1536) == bytes.prefix(512))
                #expect(bus.memoryWrites == stores + 1)
            }
            bus.resetDevices()
            try transfer(&bus, command: 1, address: base + mirror + 0x4000)
            #expect(try bus.longRead(at: base + 0x4000) == 0x0001_0203)
            #expect(disk.status == .ok && disk.completed == 512)
        }
    }

    @Test(arguments: MachineType.allCases)
    func invalidSpansLeaveRAMAndDiskUntouched(board: MachineType) throws {
        try image { url, bytes in
            let small = board.isTurbo || board.isColor ? 2 : 1
            var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), machine: board,
                                 ramBankMegabytes: [small, 0, small, small])
            let disk = try PVBlockDevice(url: url)
            bus.pvBlock = disk
            let base = NeXTBus.ramBase, window = UInt32(bus.ramBanks.windowBytes)
            try bus.writeLong(0x1234_5678, at: base + window - 128)
            let snapshot = bus.ramBytes, stores = bus.memoryWrites
            let version = bus.codeVersion(at: base + window - 128)
            let addresses = [base - 128, base + window, base + window - 128,
                             base + 2 * window - 128, base + 4 * window - 128, UInt32.max - 127]
            for address in addresses {
                for command: UInt32 in [1, 2] {
                    try transfer(&bus, command: command, address: address)
                    #expect(disk.status == .invalidRange && disk.completed == 0)
                    #expect(bus.ramBytes == snapshot && bus.memoryWrites == stores)
                    #expect(bus.codeVersion(at: base + window - 128) == version)
                    #expect(disk.readBytes == 0 && disk.writeBytes == 0)
                    #expect(try Data(contentsOf: url) == bytes)
                }
            }
        }
    }

    @Test func readTransformsSeeTheWholeBufferAcrossAMirror() throws {
        try image { url, bytes in
            var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), ramBankMegabytes: [1, 0, 0, 0])
            let disk = try PVBlockDevice(url: url)
            bus.pvBlock = disk
            var seen: [UInt8] = []
            disk.transformRead = { memory in
                seen = Array(memory)
                memory[127] = 0xAA
                memory[128] = 0xBB
            }
            try transfer(&bus, command: 1, address: 0x040F_FF80)
            #expect(seen == Array(bytes.prefix(512)))
            #expect(try bus.readWord(at: 0x040F_FFFF) == 0xAABB)
            #expect(try bus.readByte(at: 0x0400_0000) == 0xBB)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func partialReadsOnlyInvalidateAndTransformCompletedBytes() throws {
        try image { url, bytes in
            var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), ramBankMegabytes: [1, 0, 0, 0])
            let disk = try PVBlockDevice(url: url)
            bus.pvBlock = disk
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: 128)
            var transformed = 0
            disk.transformRead = { transformed = $0.count }
            let untouched = bus.codeVersion(at: 0x0400_0000)
            try transfer(&bus, command: 1, address: 0x040F_FF80)
            #expect(disk.status == .ioError && disk.completed == 128)
            #expect(transformed == 128 && disk.readBytes == 128)
            #expect(Array(bus.ramBytes[0xF_FF80..<0x10_0000]) == Array(bytes.prefix(128)))
            #expect(bus.ramPages[0xFF] == 1 && bus.codeVersion(at: 0x0400_0000) == untouched)
            #expect(bus.ramEpoch == 0 && bus.memoryWrites == 1)
        }
    }
}
