import Foundation
import Testing
import NeXTTurboMemoryController

private func word(_ chip: TMC, _ offset: UInt32) -> UInt32 {
    (0..<4).reduce(0) { $0 << 8 | UInt32(chip.readByte(offset + $1)) }
}

@Test func tmcRegisterPageMatchesByteModel() {
    for station in [false, true] {
        for color in [false, true] {
            var chip = TMC(station: station, color: color)
            var interrupts: UInt32 = 0x4000
            var expected = [UInt8](repeating: 0, count: 65_536)
            let identity: UInt32 = !station ? 0x0FFF_8FDF : color ? 0xFFFF_5FDF : 0xFFFF_4FDF
            for (offset, value) in [(0, identity), (16, 0x0D17_038F), (136, 0x3104_8118), (140, 0x1043_0340)] {
                for byte in 0..<4 { expected[offset + byte] = UInt8(truncatingIfNeeded: value >> ((3 - byte) * 8)) }
            }
            for offset in 0..<65_536 { #expect(chip.readByte(UInt32(offset)) == expected[offset]) }
            for offset in 0..<65_536 {
                let value = UInt8(truncatingIfNeeded: offset &* 37 &+ 91)
                chip.writeByte(value, offset: UInt32(offset), interrupts: &interrupts)
                switch offset {
                case 16...19, 136...143: expected[offset] = offset == 18 ? value & 0xFB : value
                case 35: expected[offset] = value & 1
                case 128: expected[offset] = value & 0xFE
                default: break
                }
                #expect(chip.readByte(UInt32(offset)) == expected[offset])
            }
            for offset in 0..<65_536 { #expect(chip.readByte(UInt32(offset)) == expected[offset]) }
            #expect(interrupts == 0x4000)
            for offset: UInt32 in [65_536, 0xFFFF_FF80, 0xFFFF_FF88, 0xFFFF_FFFF] {
                chip.writeByte(0xFF, offset: offset, interrupts: &interrupts)
                #expect(chip.readByte(offset) == 0)
            }
        }
    }
}

@Test func tmcByteWritesCopiesAndReset() {
    var chip = TMC(station: true, color: true), interrupts: UInt32 = 0
    for offset: UInt32 in [16, 17, 18, 19, 136, 137, 138, 139, 140, 141, 142, 143] {
        for value in UInt8.min...UInt8.max {
            let snapshot = chip
            let before = word(snapshot, offset & ~3)
            chip.writeByte(value, offset: offset, interrupts: &interrupts)
            let shift = (3 - (offset & 3)) * 8
            let stored = offset == 18 ? value & 0xFB : value
            #expect(word(chip, offset & ~3) == before & ~(0xFF << shift) | UInt32(stored) << shift)
            #expect(word(snapshot, offset & ~3) == before)
        }
    }
    let snapshot = chip
    chip.displaySize = (1920, 1080)
    #expect(word(chip, 136) & 0xFFF == 480)
    #expect(word(chip, 140) & 0xFFF == 1080)
    chip.reset()
    #expect(word(chip, 16) == 0x0D17_038F)
    #expect(word(chip, 136) == 0x3104_81E0)
    #expect(word(chip, 140) == 0x1043_0438)
    #expect(word(snapshot, 136) == 0xFFFF_FFFF)
    chip.displaySize = nil
    #expect(word(chip, 136) == 0x3104_8118)
    #expect(word(chip, 140) == 0x1043_0340)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_TMC_BANK_BENCHMARK"] == "1"))
func tmcRegisterBankBenchmark() {
    let offsets: [UInt32] = [16, 17, 18, 19, 136, 137, 138, 139, 140, 141, 142, 143]
    let rounds = 32_768
    let expected = (0..<rounds).reduce(UInt64(0)) { total, i in
        total + offsets.enumerated().reduce(UInt64(0)) { sum, entry in
            let value = UInt8(truncatingIfNeeded: i + entry.offset)
            return sum + UInt64(entry.element == 18 ? value & 0xFB : value)
        }
    }
    for retained in [false, true] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var chip = TMC(station: true, color: true), interrupts: UInt32 = 0
            var snapshots: [TMC] = []
            if retained { snapshots.reserveCapacity(rounds) }
            var checksum: UInt64 = 0
            let start = ProcessInfo.processInfo.systemUptime
            for i in 0..<rounds {
                for (j, offset) in offsets.enumerated() {
                    chip.writeByte(UInt8(truncatingIfNeeded: i + j), offset: offset, interrupts: &interrupts)
                    checksum += UInt64(chip.readByte(offset))
                }
                checksum += UInt64(chip.readByte(200))
                if retained { snapshots.append(chip) }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(checksum == expected)
            #expect(interrupts == 0)
            for (i, saved) in snapshots.enumerated() {
                for (j, offset) in offsets.enumerated() {
                    let value = UInt8(truncatingIfNeeded: i + j)
                    #expect(saved.readByte(offset) == (offset == 18 ? value & 0xFB : value))
                }
            }
            if sample != 0 { samples.append(elapsed) }
        }
        print("TMC BANK retained=\(retained) checksum=\(expected) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
