import Foundation
import Testing
import Intel82077

private let commandLengths: [Int: Int] = [4: 1, 7: 1, 10: 1, 18: 1, 3: 2, 15: 2, 19: 3, 13: 5,
                                       2: 8, 5: 8, 6: 8, 9: 8, 12: 8, 17: 8, 22: 8, 25: 8, 29: 8]

@Test func floppyCommandCollectionBoundaries() throws {
    for raw in 0...255 {
        let op = UInt8(raw), base = raw & 31, count = commandLengths[raw & 31, default: 0]
        var chip = Floppy(), interrupts: UInt32 = 0
        let bytes = [op] + [UInt8](repeating: 0, count: count)
        for byte in bytes.dropLast() {
            try chip.write(byte, to: 5, now: 0, interrupts: &interrupts)
            #expect(chip.deadline == nil)
            #expect(chip.read(4, interrupts: &interrupts) == 0x80)
        }
        let unsupported = [2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29].contains(base) || (base == 15 && raw & 128 != 0)
        if unsupported {
            #expect(throws: Floppy.Unsupported.command(op)) {
                try chip.write(bytes.last!, to: 5, now: 0, interrupts: &interrupts)
            }
        } else {
            try chip.write(bytes.last!, to: 5, now: 0, interrupts: &interrupts)
        }
        // A completed or rejected command must not retain its parameter phase.
        try chip.write(8, to: 5, now: 0, interrupts: &interrupts)
        #expect(chip.read(4, interrupts: &interrupts) & 0xC0 == 0xC0)
        _ = chip.read(5, interrupts: &interrupts)
        _ = chip.read(5, interrupts: &interrupts)
        #expect(chip.read(4, interrupts: &interrupts) & 0xC0 == 0x80)
    }
}

@Test func floppyPartialCommandsCopyResetAndReject() throws {
    var chip = Floppy(), interrupts: UInt32 = 0
    for byte: UInt8 in [15, 0] { try chip.write(byte, to: 5, now: 10, interrupts: &interrupts) }
    var copy = chip
    try chip.write(3, to: 5, now: 10, interrupts: &interrupts)
    try copy.write(7, to: 5, now: 10, interrupts: &interrupts)
    #expect(chip.deadline == 48_010)
    #expect(copy.deadline == 112_010)
    for (var state, expected) in [(chip, UInt8(3)), (copy, UInt8(7))] {
        try state.write(8, to: 5, now: 10, interrupts: &interrupts)
        #expect(state.read(5, interrupts: &interrupts) == 0x20)
        #expect(state.read(5, interrupts: &interrupts) == expected)
    }
    for prefix in 1...8 {
        var state = Floppy()
        for byte in ([UInt8(6)] + [UInt8](repeating: 0, count: 7)).prefix(prefix) {
            try state.write(byte, to: 5, now: 0, interrupts: &interrupts)
        }
        state.reset(interrupts: &interrupts)
        try state.write(8, to: 5, now: 0, interrupts: &interrupts)
        #expect(state.read(5, interrupts: &interrupts) == 0)
        #expect(state.read(5, interrupts: &interrupts) == 0)
    }
    var configured = Floppy()
    for byte: UInt8 in [19, 0, 0] { try configured.write(byte, to: 5, now: 0, interrupts: &interrupts) }
    #expect(throws: Floppy.Unsupported.pretrack(255)) {
        try configured.write(255, to: 5, now: 0, interrupts: &interrupts)
    }
    try configured.write(8, to: 5, now: 0, interrupts: &interrupts)
    #expect(configured.read(5, interrupts: &interrupts) == 0)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_FLOPPY_COMMAND_BENCHMARK"] == "1"))
func floppyCommandBenchmark() throws {
    let rounds = 65_536
    for command: [UInt8] in [[3, 0xA0, 0], [19, 0, 0x40, 0], [6, 1, 0, 0, 1, 2, 1, 0, 0]] {
        for retained in [false, true] {
            var samples: [Double] = []
            for sample in 0..<8 {
                var chip = Floppy(), interrupts: UInt32 = 0
                var snapshots: [Floppy] = []
                snapshots.reserveCapacity(retained ? rounds : 0)
                var checksum = 0
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<rounds {
                    for byte in command.dropLast() { try chip.write(byte, to: 5, now: 0, interrupts: &interrupts) }
                    if retained { snapshots.append(chip) }
                    try chip.write(command.last!, to: 5, now: 0, interrupts: &interrupts)
                    checksum += Int(chip.read(4, interrupts: &interrupts))
                }
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
                #expect(checksum == rounds * 128)
                #expect(snapshots.count == (retained ? rounds : 0))
                for var saved in snapshots {
                    try saved.write(command.last!, to: 5, now: 0, interrupts: &interrupts)
                    #expect(saved.deadline == (command[0] == 6 ? 1_000 : nil))
                }
                if sample > 0 { samples.append(elapsed) }
            }
            print("FLOPPY_COMMAND op=\(command[0]) retained=\(retained) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
        }
    }
}
