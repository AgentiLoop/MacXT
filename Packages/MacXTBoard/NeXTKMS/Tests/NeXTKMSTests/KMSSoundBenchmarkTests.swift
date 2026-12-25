import Foundation
import Testing
import EmulatorAudio
import NeXTKMS

private struct WholeRAM: SoundOutputDMA {
    mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int> { 0..<ram.count }
}

/// Plays `rounds` DMA buffers of 2 KiB in sound mode `mode` (0, $10 doubled, $30 doubled with
/// silence) with de-emphasis on or off and the volume word `volume`; returns a checksum of
/// every sample the sink received.
private func played(mode: UInt8, deemphasis: Bool, volume: UInt8?, rounds: Int) throws -> Int {
    var chip = KMS()
    let sink = SoundBuffer()
    chip.sink = sink
    var interrupts: UInt32 = 0
    var dma = WholeRAM()
    func send(_ command: UInt8, _ data: UInt32) throws {
        try chip.writeByte(command, at: 3, interrupts: &interrupts)
        try chip.writeData(data, interrupts: &interrupts)
    }
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try send(0x0F | mode, 0)
    if deemphasis { try send(0xC4, 0x0800_0000) }
    // Clock an 11-bit volume word in on rising clock edges, then strobe it.
    if let volume {
        let word = 0x700 | UInt16(volume)
        for bit in stride(from: 10, through: 0, by: -1) {
            let b = UInt8(word >> UInt16(bit) & 1) << 1
            let base: UInt8 = deemphasis ? 0x08 : 0
            try send(0xC4, UInt32(base | b) << 24)
            try send(0xC4, UInt32(base | b | 4) << 24)
        }
        try send(0xC4, UInt32(deemphasis ? 0x09 : 0x01) << 24)
    }
    let ram = (0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 77 &+ $0 >> 3) }
    var checksum = 0
    for _ in 0..<rounds {
        chip.passSoundOut(quietMicroseconds: 1_000_000)
        chip.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &interrupts)
        for (i, s) in sink.take(frames: 8192).enumerated() { checksum &+= Int(s) &* (i % 7 + 1) }
    }
    return checksum
}

@Test func kmsSoundSamplesAreStable() throws {
    var results: [Int] = []
    for mode: UInt8 in [0, 0x10, 0x30] {
        for deemphasis in [false, true] {
            for volume: UInt8? in [nil, 0x47, 0x8C] {
                results.append(try played(mode: mode, deemphasis: deemphasis, volume: volume, rounds: 3))
            }
        }
    }
    print("KMS SOUND CHECKSUMS \(results)")
    #expect(results == kmsSoundChecksums)
}

private let kmsSoundChecksums = [187782, 474090, -323268, 71586, 45030, 35563, 27198, 751296, -845739, 106265, 260885, -174345,
                                 -518475, -233988, -365637, -115929, 2908, -146178]

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_KMS_BENCHMARK"] == "1"))
func kmsSoundBenchmark() throws {
    for (mode, deemphasis) in [(UInt8(0), false), (0, true), (0x30, true)] {
        for volume: UInt8? in [nil, 0x47] {
            let start = ProcessInfo.processInfo.systemUptime
            let checksum = try played(mode: mode, deemphasis: deemphasis, volume: volume, rounds: 4_000)
            print(String(format: "KMS BENCH mode %02X deemphasis %d volume %d: %.6f s checksum %d", mode, deemphasis ? 1 : 0,
                         volume.map(Int.init) ?? -1, ProcessInfo.processInfo.systemUptime - start, checksum))
        }
    }
}
