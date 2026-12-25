import Foundation
import Testing
import EmulatorAudio
import NeXTKMS

private struct MutedDMA: SoundOutputDMA {
    var requests = 0
    mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        requests += 1
        return 1..<ram.count
    }
}

private struct MutedRig {
    var chip = KMS()
    let sink = SoundBuffer()
    var interrupts: UInt32 = 0x4000_0000
    var dma = MutedDMA()

    init(mode: UInt8) throws {
        chip.sink = sink
        chip.revision = 1
        try chip.writeByte(2, at: 2, interrupts: &interrupts)
        try send(0x0F | mode, 0)
    }

    mutating func send(_ command: UInt8, _ data: UInt32) throws {
        try chip.writeByte(command, at: 3, interrupts: &interrupts)
        try chip.writeData(data, interrupts: &interrupts)
    }

    mutating func control(muted: Bool, deemphasis: Bool) throws {
        try send(0xC4, UInt32((muted ? 0x10 : 0) | (deemphasis ? 8 : 0)) << 24)
    }

    mutating func play(_ ram: [UInt8]) -> [Int16] {
        chip.passSoundOut(quietMicroseconds: 1_000_000)
        chip.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &interrupts)
        return sink.take(frames: 8192)
    }
}

@Test func kmsMutedSamplesKeepTimingAndFilterHistory() throws {
    for mode: UInt8 in [0, 0x10, 0x20, 0x30] {
        for deemphasis in [false, true] {
            var muted = try MutedRig(mode: mode)
            var reference = try MutedRig(mode: mode)
            // Different gains on each channel must not affect muted samples.
            for command: UInt32 in [0x4700_0000, 0x8C00_0000] {
                try muted.send(0xC2, command)
                try reference.send(0xC2, command)
            }
            try muted.control(muted: false, deemphasis: true)
            try reference.control(muted: false, deemphasis: true)
            let seed: [UInt8] = [99, 0x7F, 0xFF, 0x80, 0]
            #expect(muted.play(seed) == reference.play(seed))
            try muted.control(muted: true, deemphasis: deemphasis)
            try reference.control(muted: false, deemphasis: deemphasis)
            for count in [1, 2, 3, 4, 5, 8, 9, 33, 2050] {
                let ram = (0..<count).map { UInt8(truncatingIfNeeded: $0 * 77 + count) }
                let actual = muted.play(ram)
                let audible = reference.play(ram)
                let copies = mode & 0x10 != 0 ? 2 : 1
                #expect(actual == [Int16](repeating: 0, count: (count - 1) / 4 * 2 * copies))
                #expect(actual.count == audible.count)
                #expect(muted.chip.soundOutQuietMicroseconds == reference.chip.soundOutQuietMicroseconds)
                #expect(muted.interrupts == reference.interrupts)
                #expect(muted.dma.requests == reference.dma.requests)
            }
            // Muting must neither freeze an enabled filter nor advance a disabled filter.
            try muted.control(muted: false, deemphasis: true)
            try reference.control(muted: false, deemphasis: true)
            #expect(muted.play(seed) == reference.play(seed))
            try muted.control(muted: true, deemphasis: deemphasis)
            try muted.send(0xC7, 0x7FFF_8000)
            let copies = mode & 0x10 != 0 ? 2 : 1
            #expect(muted.sink.take(frames: 8) == [Int16](repeating: 0, count: 2 * copies))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_KMS_MUTED_BENCHMARK"] == "1"))
func kmsMutedBenchmark() throws {
    let ram = (0..<2049).map { UInt8(truncatingIfNeeded: $0 * 77) }
    for mode: UInt8 in [0, 0x30] {
        for deemphasis in [false, true] {
            var rig = try MutedRig(mode: mode)
            try rig.control(muted: true, deemphasis: deemphasis)
            _ = rig.play(ram)
            var samples: [Double] = []
            for _ in 0..<7 {
                var checksum = 0, count = 0
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<4000 {
                    let output = rig.play(ram)
                    count += output.count
                    for sample in output { checksum &+= Int(sample) }
                }
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                #expect(checksum == 0)
                #expect(count == 4000 * 1024 * (mode == 0 ? 1 : 2))
            }
            #expect(rig.dma.requests == 28_001)
            print("KMS MUTED mode \(mode) deemphasis \(deemphasis) samples_ms \(samples) median_ms \(samples.sorted()[3])")
        }
    }
}
