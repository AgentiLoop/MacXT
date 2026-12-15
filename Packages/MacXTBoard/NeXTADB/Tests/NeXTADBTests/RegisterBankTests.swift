import Foundation
import Testing
import NeXTADB

@Test func adbRegisterBanksPreserveSparseDecodeAndCopies() {
    let readable: [UInt32] = [0, 8, 24, 40, 48, 56, 128, 136]
    let writable: [UInt32] = [0, 8, 16, 24, 32, 48, 56, 128, 136]
    let stored: [UInt32] = [8, 24, 48, 56, 128, 136]
    var chip = ADB(), line: UInt32 = 0x8000_0101
    for offset in UInt32(0)..<65536 {
        #expect((chip.readLong(offset) != nil) == readable.contains(offset))
        #expect(chip.writeLong(0, register: offset, interrupts: &line) == writable.contains(offset))
    }
    for offset in [UInt32.max, 0x8000_0000, 0xFFFF_FF88] {
        #expect(chip.readLong(offset) == nil)
        #expect(!chip.writeLong(.max, register: offset, interrupts: &line))
    }
    #expect(line == 0x8000_0101)
    for value in [UInt32(0), 1, 0x1234_5678, 0x8000_0000, .max] {
        for (index, offset) in stored.enumerated() {
            let written = value ^ UInt32(index)
            #expect(chip.writeLong(written, register: offset, interrupts: &line))
        }
        let snapshot = chip
        for (index, offset) in stored.enumerated() {
            let expected = (value ^ UInt32(index)) & (offset == 56 ? 0x7F : .max)
            #expect(snapshot.readLong(offset) == expected)
            #expect(chip.writeLong(0, register: offset, interrupts: &line))
            #expect(snapshot.readLong(offset) == expected)
            #expect(chip.readLong(offset) == 0)
        }
    }
}

@Test func adbControlCombinationsPreserveStatusAndForeignInterrupts() {
    for control in UInt32(0)..<256 {
        for mask in [UInt32(0), 4, 8, .max] {
            var chip = ADB(), line: UInt32 = 0x8000_0101
            #expect(chip.writeLong(mask, register: 8, interrupts: &line))
            let snapshot = chip
            #expect(chip.writeLong(control, register: 32, interrupts: &line))
            let pending: UInt32 = (control & 4 != 0 ? 4 : 0) | (control & 8 != 0 ? 8 : 0)
            #expect(chip.readLong(0) == pending)
            #expect(chip.readLong(40) == (control & 4 != 0 ? 4 : 0))
            #expect(line == 0x8000_0101 | (pending & mask != 0 ? ADB.interrupt : 0))
            #expect(snapshot.readLong(0) == 0)
            #expect(snapshot.readLong(40) == 0)
            #expect(chip.writeLong(.max, register: 16, interrupts: &line))
            #expect(chip.readLong(0) == .max)
            #expect(line == 0x8000_0101 | (mask != 0 ? ADB.interrupt : 0))
            #expect(chip.writeLong(.max, register: 0, interrupts: &line))
            #expect(chip.readLong(0) == 0)
            #expect(line == 0x8000_0101)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ADB_BANK_BENCHMARK"] == "1"))
func adbRegisterBankBenchmark() {
    let rounds = 32768
    for retained in [false, true] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var chip = ADB(), line: UInt32 = 0
            var snapshots: [ADB] = []
            if retained { snapshots.reserveCapacity(rounds) }
            var checksum: UInt64 = 0
            let start = ProcessInfo.processInfo.systemUptime
            for index in 0..<rounds {
                let value = UInt32(index)
                _ = chip.writeLong(value, register: 128, interrupts: &line)
                _ = chip.writeLong(~value, register: 136, interrupts: &line)
                _ = chip.writeLong(value, register: 56, interrupts: &line)
                _ = chip.writeLong(12, register: 8, interrupts: &line)
                _ = chip.writeLong(12, register: 32, interrupts: &line)
                checksum += UInt64(chip.readLong(128)!) + UInt64(chip.readLong(136)!)
                checksum += UInt64(chip.readLong(56)!) + UInt64(chip.readLong(0)!)
                _ = chip.writeLong(12, register: 0, interrupts: &line)
                if retained { snapshots.append(chip) }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(checksum == UInt64(rounds) * UInt64(UInt32.max) + UInt64(rounds * 12 + rounds * 127 / 2))
            #expect(line == 0)
            for (index, snapshot) in snapshots.enumerated() {
                #expect(snapshot.readLong(128) == UInt32(index))
                #expect(snapshot.readLong(136) == ~UInt32(index))
                #expect(snapshot.readLong(56) == UInt32(index & 127))
                #expect(snapshot.readLong(0) == 0)
                #expect(snapshot.readLong(40) == 4)
            }
            if sample > 0 { samples.append(elapsed) }
        }
        print("ADB BANK retained=\(retained) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
