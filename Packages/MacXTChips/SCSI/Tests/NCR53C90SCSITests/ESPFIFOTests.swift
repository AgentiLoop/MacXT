import Foundation
import Testing
import NCR53C90SCSI

@Test func espFIFOOrderingOverflowAndCopies() throws {
    for variant in [false, true] {
        for shift in 0..<16 {
            var chip = ESP(is53C90A: variant)
            var interrupts: UInt32 = 0
            var expected: [UInt8] = []
            for value in 0..<shift {
                try chip.writeByte(UInt8(value), at: 0x02014002, interrupts: &interrupts)
                _ = try chip.readByte(at: 0x02014002, interrupts: &interrupts)
            }
            for round in 0..<40 {
                for index in 0..<11 {
                    let value = UInt8(truncatingIfNeeded: round * 11 + index)
                    try chip.writeByte(value, at: 0x02014002, interrupts: &interrupts)
                    if expected.count == 16 { expected[15] = value } else { expected.append(value) }
                }
                #expect(try chip.readByte(at: 0x02014007, interrupts: &interrupts) == UInt8(expected.count))
                if round > 1 { #expect(try chip.readByte(at: 0x02014004, interrupts: &interrupts) & 0x40 != 0) }
                var copy = chip
                var copyInterrupts = interrupts
                for value in expected {
                    #expect(try copy.readByte(at: 0x02014002, interrupts: &copyInterrupts) == value)
                }
                #expect(try copy.readByte(at: 0x02014002, interrupts: &copyInterrupts) == 0)
                for _ in 0..<7 {
                    #expect(try chip.readByte(at: 0x02014002, interrupts: &interrupts) == expected.removeFirst())
                }
            }
            try chip.writeByte(1, at: 0x02014003, interrupts: &interrupts)
            #expect(try chip.readByte(at: 0x02014007, interrupts: &interrupts) == 0)
            try chip.writeByte(0xA5, at: 0x02014002, interrupts: &interrupts)
            chip.reset(interrupts: &interrupts)
            #expect(try chip.readByte(at: 0x02014007, interrupts: &interrupts) == 0)
            #expect(try chip.readByte(at: 0x02014002, interrupts: &interrupts) == 0)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ESP_FIFO_BENCHMARK"] == "1"))
func espFIFOBenchmark() throws {
    let rounds = 65_536
    for depth in [1, 16] {
        for copied in [false, true] {
            var samples: [Double] = []
            for sample in 0..<8 {
                var chip = ESP(is53C90A: true)
                var interrupts: UInt32 = 0
                var sum: UInt64 = 0
                var saved: [ESP] = []
                saved.reserveCapacity(rounds)
                let start = ProcessInfo.processInfo.systemUptime
                for round in 0..<rounds {
                    for index in 0..<depth {
                        try chip.writeByte(UInt8(truncatingIfNeeded: round + index), at: 0x02014002, interrupts: &interrupts)
                    }
                    if copied { saved.append(chip) }
                    for _ in 0..<depth {
                        sum += UInt64(try chip.readByte(at: 0x02014002, interrupts: &interrupts))
                    }
                }
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                #expect(sum == UInt64(rounds * depth * 255 / 2))
                #expect(try chip.readByte(at: 0x02014007, interrupts: &interrupts) == 0)
                for index in saved.indices {
                    for byte in 0..<depth {
                        #expect(try saved[index].readByte(at: 0x02014002, interrupts: &interrupts) == UInt8(truncatingIfNeeded: index + byte))
                    }
                }
                if sample > 0 { samples.append(ms) }
            }
            print("ESP_FIFO depth=\(depth) copied=\(copied) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
        }
    }
}
