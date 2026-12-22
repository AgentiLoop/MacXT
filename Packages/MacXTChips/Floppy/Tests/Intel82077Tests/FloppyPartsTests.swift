import EmulatorMedia
import Foundation
import Testing
@testable import Intel82077

@Test func aDisketteLaysItsSectorsEndToEnd() throws {
    for density in Density.allCases {
        let disk = try #require(Diskette(Media(data: Data(count: density.byteCount))))
        var expected = 0
        for cylinder in 0..<80 {
            for head in 0..<2 {
                for sector in 1...density.sectors {
                    #expect(disk.offset(cylinder: cylinder, head: head, sector: sector) == expected)
                    expected += 512
                }
                #expect(disk.offset(cylinder: cylinder, head: head, sector: 0) == nil)
                #expect(disk.offset(cylinder: cylinder, head: head, sector: density.sectors + 1) == nil)
            }
        }
        #expect(expected == density.byteCount)
    }
    #expect(Floppy.sizes == [737_280, 1_474_560, 2_949_120])
}

@Test func resultBytesComeOutInOrderAndThenZeros() {
    var results = ResultBytes(0x60, 0x80, 0, 5, 1, 0x13, 2)
    let read = (0..<9).map { _ in results.next() }
    #expect(read == [0x60, 0x80, 0, 5, 1, 0x13, 2, 0, 0] && results.isEmpty)
}

/// A channel that moves lines of up to sixteen bytes, or single ones, over a buffer that starts and
/// ends off a line.
private struct LineChannel: FloppyDMA {
    var next: Int, limit: Int
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        while next < limit, let byte = nextByte() { ram[next] = byte; next += 1 }
    }
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        while next < limit, accept(ram[next]) { next += 1 }
    }
    mutating func floppyToMemory(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8], interrupts: inout UInt32) throws {
        while next < limit {
            let got = nextBytes(min(16 - next % 16, limit - next))
            for index in 0..<got.count { ram[next + index] = got.bytes[index] }
            next += got.count
            if got.count == 0 { return }
        }
    }
    mutating func floppyFromMemory(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws {
        while next < limit {
            var bytes = SIMD16<UInt8>.zero
            let count = min(16 - next % 16, limit - next)
            for index in 0..<count { bytes[index] = ram[next + index] }
            let taken = acceptBytes(bytes, count)
            next += taken
            if taken < count { return }
        }
    }
}

private func finished(_ command: [UInt8], _ chip: inout Floppy, _ dma: inout LineChannel, _ ram: inout [UInt8]) throws -> [UInt8] {
    var interrupts: UInt32 = 0
    for byte in command { try chip.write(byte, to: 5, now: 0, interrupts: &interrupts) }
    while let due = chip.deadline { try chip.event(now: due, dma: &dma, ram: &ram, interrupts: &interrupts) }
    return (0..<7).map { _ in chip.read(5, interrupts: &interrupts) }
}

private func readied(_ media: Media) throws -> Floppy {
    var chip = Floppy(), interrupts: UInt32 = 0
    try chip.insert(media)
    for (register, value) in [(2, 4), (5, 0x13), (5, 0), (5, 0x58), (5, 0), (8, 0x40)] as [(UInt32, UInt8)] {
        try chip.write(value, to: register, now: 0, interrupts: &interrupts)
    }
    return chip
}

/// Off its lines a channel takes a sector in pieces, and gets every byte of it once; a file that
/// has shrunk since it was opened ends a read with a data error.
@Test func sectorsCrossInLinesAndAShortFileIsADataError() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let image = Data((0..<1_474_560).map { UInt8(truncatingIfNeeded: $0 &* 11 ^ $0 >> 9) })
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var chip = try readied(Media(url: url, writable: true)), ram = [UInt8](repeating: 0, count: 2048)
    var dma = LineChannel(next: 5, limit: 5 + 1024)
    let read = try finished([0x46, 0, 0, 0, 3, 2, 4, 0x1B, 0xFF], &chip, &dma, &ram)
    #expect(read == [0x60, 0x80, 0, 0, 0, 5, 2] && dma.next == 5 + 1024)
    #expect(Array(ram[5..<1029]) == Array(image[1024..<2048]) && ram[4] == 0 && ram[1029] == 0)

    dma = LineChannel(next: 5, limit: 5 + 1024)
    let written = try finished([0x45, 4, 0, 1, 7, 2, 8, 0x1B, 0xFF], &chip, &dma, &ram)
    #expect(written == [0x64, 0x80, 0, 0, 1, 9, 2])
    let file = try Data(contentsOf: url)
    #expect(file[(24 * 512)..<(26 * 512)] == image[1024..<2048])

    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: 512)
    try handle.close()
    dma = LineChannel(next: 0, limit: 1024)
    let short = try finished([0x46, 0, 0, 0, 1, 2, 2, 0x1B, 0xFF], &chip, &dma, &ram)
    #expect(short == [0x60, 0x20, 0x20, 0, 0, 2, 2] && dma.next == 512)
}
