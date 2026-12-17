import Foundation
import Testing
import Bt463RAMDAC

private func select(_ chip: inout Bt463, _ address: Int) {
    chip.writeByte(UInt8(truncatingIfNeeded: address), register: 0)
    chip.writeByte(UInt8(truncatingIfNeeded: address >> 8), register: 1)
}

private let registers = [0x100, 0x101] + Array(0x201...0x203)
    + Array(0x205...0x20F) + Array(0x300...0x30F)

private func width(_ address: Int) -> Int {
    [0x100, 0x101, 0x20E, 0x20F].contains(address) || (0x300...0x30F).contains(address) ? 3 : 1
}

@Test func bt463CompactStorageOracle() {
    var chip = Bt463()
    for (slot, address) in registers.enumerated() {
        select(&chip, address)
        for lane in 0..<width(address) {
            chip.writeByte(UInt8(slot * 7 + lane + 1), register: 2)
        }
    }
    for address in 0..<4096 {
        select(&chip, address)
        let slot = registers.firstIndex(of: address)
        let count = slot == nil ? 1 : width(address)
        for lane in 0..<count {
            let expected: UInt8 = address == 0x200 ? 0x2A : address == 0x220 ? 0x0A
                : slot.map { UInt8($0 * 7 + lane + 1) } ?? 0
            #expect(chip.readByte(2) == expected)
        }
        let next = slot != nil || address == 0x200 || address == 0x220 ? address + 1 : address
        #expect(chip.readByte(0) == UInt8(truncatingIfNeeded: next))
        #expect(chip.readByte(1) == UInt8(next >> 8))
        if slot == nil {
            select(&chip, address)
            chip.writeByte(0xFF, register: 2)
            select(&chip, address)
            #expect(chip.readByte(2) == (address == 0x200 ? 0x2A : address == 0x220 ? 0x0A : 0))
        }
    }
    for (slot, address) in registers.enumerated() {
        var copy = chip
        select(&copy, address)
        for _ in 0..<width(address) { copy.writeByte(0xFE, register: 2) }
        select(&chip, address)
        select(&copy, address)
        for lane in 0..<width(address) {
            #expect(chip.readByte(2) == UInt8(slot * 7 + lane + 1))
            #expect(copy.readByte(2) == 0xFE)
        }
    }
    for address in 0x300...0x30F {
        for prefix in 1...2 {
            select(&chip, address)
            for lane in 0..<prefix { chip.writeByte(UInt8(240 + lane), register: 2) }
            var copy = chip
            for _ in prefix..<3 { chip.writeByte(0xAA, register: 2); copy.writeByte(0xBB, register: 2) }
            select(&chip, address)
            select(&copy, address)
            for lane in 0..<3 {
                #expect(chip.readByte(2) == (lane < prefix ? UInt8(240 + lane) : 0xAA))
                #expect(copy.readByte(2) == (lane < prefix ? UInt8(240 + lane) : 0xBB))
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RAMDAC_STORAGE_BENCHMARK"] == "1"))
func bt463StorageBenchmark() {
    let rounds = 8192
    for retained in [false, true] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var chip = Bt463()
            var copies: [Bt463] = []
            copies.reserveCapacity(retained ? rounds : 0)
            let start = ProcessInfo.processInfo.systemUptime
            for i in 0..<rounds {
                let address = registers[i % registers.count]
                select(&chip, address)
                for lane in 0..<width(address) {
                    chip.writeByte(UInt8(truncatingIfNeeded: i + lane), register: 2)
                }
                if retained { copies.append(chip) }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            if sample > 0 { samples.append(elapsed) }
            for i in 0..<rounds where retained {
                var copy = copies[i]
                let address = registers[i % registers.count]
                select(&copy, address)
                for lane in 0..<width(address) {
                    #expect(copy.readByte(2) == UInt8(truncatingIfNeeded: i + lane))
                }
            }
            for (slot, address) in registers.enumerated() {
                let last = rounds - registers.count + slot
                select(&chip, address)
                for lane in 0..<width(address) {
                    #expect(chip.readByte(2) == UInt8(truncatingIfNeeded: last + lane))
                }
            }
        }
        print("RAMDAC retained=\(retained) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
