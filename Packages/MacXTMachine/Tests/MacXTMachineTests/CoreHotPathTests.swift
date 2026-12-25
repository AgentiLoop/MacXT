import Foundation
import Testing
@testable import MacXTMachine

private func bus() throws -> NeXTBus {
    try NeXTBus(rom: Data(repeating: 0, count: 65_536))
}

private func combined(_ old: UInt8, _ new: UInt8, _ function: UInt32) -> UInt8 {
    var result: UInt8 = 0
    for shift in stride(from: 0, through: 6, by: 2) {
        let a = Int(old >> shift & 3), b = Int(new >> shift & 3)
        let value: Int
        // In the order of the addresses (CLEANROOM_SPEC.md 3.2.2): A+B-AB, (1-A)B, ceil(A+B), AB.
        switch function {
        case 0: value = a + b - (a * b + 1) / 3
        case 1: value = a - (a * b + 1) / 3
        case 2: value = a + b > 3 ? 3 : a + b
        default: value = max(0, a + b - 3)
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
                    #expect(try wide.longRead(at: target + offset) == bytes.longRead(at: target + offset))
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

@Test func mouseRecordsMatchSearchAtLargeDistances() {
    let distances = [0, 1, 47, 48, 49, 69, 70, 629, 630, 631, 10_000, Int.max]
    #expect(MouseRecord.ladder.allSatisfy { $0.dx * $0.factor <= 48 && $0.dy * $0.factor <= 48 && $0.reach <= 64 })
    for width in distances {
        for height in distances {
            let coarse = MouseRecord(dx: min(63, width / 10), dy: min(63, height / 10), factor: 10)
            let seed = MouseRecord.size(coarse.dx, coarse.dy) >= 7 ? coarse : MouseRecord(dx: 0, dy: 0, factor: 1)
            let expected = MouseRecord.ladder.reduce(seed) { held, next in
                next.fits(width, height) && next.reach > held.reach ? next : held
            }
            for signX in [-1, 1] {
                for signY in [-1, 1] {
                    #expect(MouseRecord.toward(width * signX, height * signY)
                        == MouseRecord(dx: expected.dx * signX, dy: expected.dy * signY, factor: expected.factor))
                }
            }
        }
    }
}

@Test func aliasWritesPreserveCopiedMemory() throws {
    var original = try bus()
    try original.writeLong(0x1234_5678, at: NeXTBus.ramBase)
    try original.writeLong(0x1234_5678, at: NeXTBus.videoBase)
    var copy = original
    try copy.writeLong(0xFFFF_FFFF, at: 0x1000_0000)
    try copy.writeWord(0xFFFF, at: 0x0E00_0000)
    #expect(try original.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
    #expect(try original.longRead(at: NeXTBus.videoBase) == 0x1234_5678)
    #expect(try copy.longRead(at: NeXTBus.ramBase) == 0xFFFF_FFFF)
    #expect(try copy.longRead(at: NeXTBus.videoBase) == 0xFFFF_5678)
}

@Test func aliasGuestExecutionMatchesStepwise() throws {
    var rom = Data(repeating: 0, count: 65_536)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00])
    // MOVE.L #$12345678,$1C000000; BRA back to MOVE.L.
    rom.replaceSubrange(0x100..<0x10C, with: [0x23, 0xFC, 0x12, 0x34, 0x56, 0x78, 0x1C, 0x00, 0x00, 0x00, 0x60, 0xF4])
    let batched = try NeXTMachine(rom: rom, model: .m68040)
    let stepwise = try NeXTMachine(rom: rom, model: .m68040)
    try batched.run(instructions: 10_000)
    try stepwise.runStepwise(instructions: 10_000)
    #expect(batched.instructions == 10_000)
    #expect(batched.cpu.m68040 == stepwise.cpu.m68040)
    #expect(batched.bus.ram == stepwise.bus.ram)
    #expect(batched.bus.memoryWrites == stepwise.bus.memoryWrites)
    #expect(batched.bus.videoWrites == stepwise.bus.videoWrites)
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
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ALIAS_SNAPSHOT_BENCHMARK"] != nil))
func aliasSnapshotWriteBenchmark() throws {
    for width in [2, 4] {
        var target = try bus()
        var samples: [Double] = []
        var copies = 0
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<1024 {
                let snapshot = target.video
                try withExtendedLifetime(snapshot) {
                    if width == 2 { try target.writeWord(0, at: 0x0D00_0000) }
                    else { try target.writeLong(0, at: 0x0D00_0000) }
                    snapshot.withUnsafeBufferPointer { before in
                        target.video.withUnsafeBufferPointer { after in
                            if before.baseAddress != after.baseAddress { copies += 1 }
                        }
                    }
                }
            }
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        #expect(target.memoryWrites == 7 * 1024 * width)
        #expect(target.videoWrites == 0)
        #expect(target.video.allSatisfy { $0 == 0 })
        print("alias snapshot width \(width) samples_ms \(samples) median_ms \(samples.sorted()[3]) copies \(copies)")
    }
}

@Test func unchangedVideoAliasesKeepSharedStorage() throws {
    var target = try bus()
    for function in UInt32(0)..<4 {
        for width in [2, 4] {
            for offset in UInt32(0)..<4 {
                let address = NeXTBus.videoBase + offset
                try target.writeLong(0x5555_5555, at: address)
                let snapshot = target.video
                let writes = target.memoryWrites, changes = target.videoWrites
                // What leaves memory as it is: black through "AB", white through the others.
                let identity: UInt32 = function == 3 ? 0xFFFF_FFFF : 0
                let alias = 0x0C00_0000 + function * 0x0100_0000 + offset
                try withExtendedLifetime(snapshot) {
                    if width == 2 { try target.writeWord(UInt16(truncatingIfNeeded: identity), at: alias) }
                    else { try target.writeLong(identity, at: alias) }
                    snapshot.withUnsafeBufferPointer { before in
                        target.video.withUnsafeBufferPointer { after in
                            #expect(before.baseAddress == after.baseAddress)
                        }
                    }
                    #expect(target.memoryWrites == writes + width)
                    #expect(target.videoWrites == changes)
                    #expect(target.video == snapshot)
                    let different: UInt32 = function == 3 ? 0 : 0xFFFF_FFFF
                    if width == 2 { try target.writeWord(UInt16(truncatingIfNeeded: different), at: alias) }
                    else { try target.writeLong(different, at: alias) }
                    #expect(target.videoWrites == changes + width)
                    #expect(target.memoryWrites == writes + width * 2)
                    for lane in 0..<width {
                        let expected = combined(0x55, UInt8(truncatingIfNeeded: different), function)
                        #expect(target.video[Int(offset) + lane] == expected)
                        #expect(snapshot[Int(offset) + lane] == 0x55)
                    }
                }
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ALIAS_CHANGED_BENCHMARK"] != nil))
func aliasChangedVideoBenchmark() throws {
    for width in [2, 4] {
        var target = try bus()
        let cells = 4096, passes = 64
        for cell in 0..<cells {
            let address = 0x0E00_0000 + UInt32(cell * width)
            if width == 2 { try target.writeWord(0xFFFF, at: address) }
            else { try target.writeLong(0xFFFF_FFFF, at: address) }
        }
        var samples: [Double] = []
        for sample in -1..<7 {
            let writes = target.memoryWrites, changes = target.videoWrites
            let start = ProcessInfo.processInfo.systemUptime
            for pass in 0..<passes {
                // White through "AB", then black through "ceil(A+B)", "(1-A)B" and "A+B-AB":
                // every write changes every pixel.
                let function = UInt32(3 - pass & 3)
                let alias = 0x0C00_0000 + function * 0x0100_0000
                let value: UInt32 = function == 3 ? 0 : 0xFFFF_FFFF
                for cell in 0..<cells {
                    let address = alias + UInt32(cell * width)
                    if width == 2 { try target.writeWord(UInt16(truncatingIfNeeded: value), at: address) }
                    else { try target.writeLong(value, at: address) }
                }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(target.memoryWrites == writes + cells * passes * width)
            #expect(target.videoWrites == changes + cells * passes * width)
            #expect(target.video.prefix(cells * width).allSatisfy { $0 == 255 })
            #expect(target.video.dropFirst(cells * width).allSatisfy { $0 == 0 })
            if sample >= 0 { samples.append(elapsed) }
        }
        let checksum = target.video.reduce(UInt64(0)) { $0 + UInt64($1) }
        #expect(checksum == UInt64(cells * width * 255))
        print("alias changed width \(width) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(checksum)")
    }
}
