import Foundation
import Testing
@testable import MacXTCore

private func bus() throws -> NeXTBus {
    try NeXTBus(rom: Data(repeating: 0, count: 65_536))
}

private func combined(_ old: UInt8, _ new: UInt8, _ function: UInt32) -> UInt8 {
    var result: UInt8 = 0
    for shift in stride(from: 0, through: 6, by: 2) {
        let a = Int(old >> shift & 3), b = Int(new >> shift & 3)
        let value: Int
        switch function {
        case 0: value = (a * b + 1) / 3
        case 1: value = min(3, a + b)
        case 2: value = (a * (3 - b) + 1) / 3
        default: value = 3 - ((3 - a) * (3 - b) + 1) / 3
        }
        result |= UInt8(value) << shift
    }
    return result
}

@Test func blendOracle() {
    for function in UInt32(0)..<4 {
        for old in UInt16(0)...255 {
            for new in UInt16(0)...255 {
                #expect(BusMemory.combinedByte(old: UInt8(old), new: UInt8(new), function: function)
                    == combined(UInt8(old), UInt8(new), function))
            }
        }
    }
}

@Test func aliasWideWritesMatchOrderedBytes() throws {
    var wide = try bus(), bytes = try bus()
    var seed: UInt32 = 0xDEAD_BEEF
    for video in [false, true] {
        for function in UInt32(0)..<4 {
            let base: UInt32 = video ? 0x0C00_0000 + function * 0x0100_0000 : 0x1000_0000 + function * 0x0400_0000
            let target: UInt32 = video ? NeXTBus.videoBase : NeXTBus.ramBase
            for width in [2, 4] {
                for offset in UInt32(0)..<257 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    try wide.writeLong(seed, at: target + offset)
                    try bytes.writeLong(seed, at: target + offset)
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let value = width == 2 ? seed & 0xFFFF : seed
                    if width == 2 { try wide.writeWord(UInt16(value), at: base + offset) }
                    else { try wide.writeLong(value, at: base + offset) }
                    for lane in 0..<width {
                        try bytes.writeByte(UInt8(truncatingIfNeeded: value >> ((width - lane - 1) * 8)),
                                            at: base + offset + UInt32(lane))
                    }
                    #expect(try wide.readLong(at: target + offset) == bytes.readLong(at: target + offset))
                    #expect(wide.memoryWrites == bytes.memoryWrites)
                    #expect(wide.videoWrites == bytes.videoWrites)
                    #expect(wide.needsAttention == bytes.needsAttention)
                }
            }
        }
    }
}

@Test func aliasBoundaryWritesMatchOrderedBytes() throws {
    for width in [2, 4] {
        for address: UInt32 in [0x13FF_FFFD, 0x17FF_FFFE, 0x1FFF_FFFF, 0x0C03_FFFD, 0x0D03_FFFF, 0x0FFF_FFFF] {
            var wide = try bus(), bytes = try bus()
            var wideFailure: String?, byteFailure: String?
            do {
                if width == 2 { try wide.writeWord(0x1234, at: address) }
                else { try wide.writeLong(0x1234_5678, at: address) }
            } catch { wideFailure = String(describing: error) }
            do {
                let value: UInt32 = width == 2 ? 0x1234 : 0x1234_5678
                for lane in 0..<width {
                    try bytes.writeByte(UInt8(truncatingIfNeeded: value >> ((width - lane - 1) * 8)),
                                        at: address &+ UInt32(lane))
                }
            } catch { byteFailure = String(describing: error) }
            #expect(wideFailure == byteFailure)
            #expect(wide.memoryWrites == bytes.memoryWrites)
            #expect(wide.videoWrites == bytes.videoWrites)
            #expect(wide.ram == bytes.ram)
            #expect(wide.video == bytes.video)
        }
    }
}

@Test func mouseRecordsMatchSearch() {
    for x in -150...150 {
        for y in -150...150 {
            let width = abs(x), height = abs(y)
            let coarse = MouseRecord(dx: min(63, width / 10), dy: min(63, height / 10), factor: 10)
            let seed = MouseRecord.size(coarse.dx, coarse.dy) >= 7 ? coarse : MouseRecord(dx: 0, dy: 0, factor: 1)
            let expected = MouseRecord.ladder.reduce(seed) { held, next in
                next.fits(width, height) && next.reach > held.reach ? next : held
            }
            #expect(MouseRecord.toward(x, y) == MouseRecord(dx: expected.dx * x.signum(), dy: expected.dy * y.signum(), factor: expected.factor))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_CORE_BENCHMARK"] != nil))
func aliasWriteBenchmark() throws {
    var target = try bus()
    var samples: [Double] = []
    for sample in 0..<7 {
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<1_000_000 {
            try target.writeLong(UInt32(truncatingIfNeeded: i &* 7919), at: 0x1C00_0000 + UInt32(i & 0xFFFF) * 4)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        samples.append(elapsed)
        print("CORE alias long sample \(sample): \(elapsed) s")
    }
    #expect(target.memoryWrites == 28_000_000)
    print("CORE alias long median: \(samples.sorted()[3]) s; checksum \(target.ram.prefix(262_144).reduce(UInt64(0)) { $0 + UInt64($1) })")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_CORE_BENCHMARK"] != nil))
func mouseRecordBenchmark() {
    var samples: [Double] = []
    var checksum = 0
    for sample in 0..<7 {
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<1_000_000 {
            let record = MouseRecord.toward(i % 151, (i * 37) % 151)
            checksum &+= record.dx + record.dy + record.factor
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        samples.append(elapsed)
        print("CORE mouse sample \(sample): \(elapsed) s")
    }
    #expect(checksum > 0)
    print("CORE mouse median: \(samples.sorted()[3]) s; checksum \(checksum)")
}
