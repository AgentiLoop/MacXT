import Foundation
import Testing
@testable import NeXTDMA

@Test func scsiBurstMatchesQueueAcrossCompaction() {
    var burst = SCSIBurst()
    var queue: [UInt8] = []
    let source = (0..<256).map { UInt8($0) }
    for step in 0..<2000 {
        if queue.count < 12 {
            if step & 1 == 0 {
                burst.appendWord(source, at: step % 252)
                queue.append(contentsOf: source[step % 252..<step % 252 + 4])
            } else {
                burst.append(UInt8(truncatingIfNeeded: step))
                queue.append(UInt8(truncatingIfNeeded: step))
            }
        }
        if step % 3 == 0 && queue.count >= 4 {
            var destination = [UInt8](repeating: 0xAA, count: 6)
            burst.moveWord(into: &destination, at: 1)
            #expect(Array(destination[1..<5]) == Array(queue.prefix(4)))
            #expect(destination[0] == 0xAA && destination[5] == 0xAA)
            queue.removeFirst(4)
        } else if step % 3 == 1 && !queue.isEmpty {
            #expect(burst.removeFirst() == queue.removeFirst())
        }
        #expect(burst.count == queue.count)
        #expect(burst.first == queue.first)
    }
    while !queue.isEmpty { #expect(burst.removeFirst() == queue.removeFirst()) }
    burst.settleIfEmpty()
    #expect(burst.isEmpty && burst.fill == 0 && !burst.ready)
}

@Test func scsiBurstCopiesPreserveQueuedBytesAndFlags() {
    for offset in 0..<16 {
        var original = SCSIBurst()
        original.restart(offset: offset)
        original.toMemory = true
        for byte in 0..<(16 - offset) { original.append(UInt8(byte)) }
        original.ready = true
        var copy = original
        #expect(copy.removeFirst() == 0)
        copy.pad(to: 16)
        #expect(original.count == 16 - offset)
        #expect(original.first == 0)
        #expect(original.fill == 16 && original.ready && original.toMemory)
        copy.restart(offset: 3)
        #expect(copy.isEmpty && copy.fill == 3 && !copy.ready && copy.toMemory)
        for byte in 0..<(16 - offset) { #expect(original.removeFirst() == UInt8(byte)) }
        original.settleIfEmpty()
        #expect(original.offset == 0 && !original.ready && original.toMemory)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BURST_BENCHMARK"] == "1"))
func scsiBurstStorageBenchmark() {
    let source = (0..<64).map { UInt8($0) }
    for sample in 0..<5 {
        var burst = SCSIBurst()
        var checksum = 0
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<250_000 {
            burst.appendWord(source, at: i & 31)
            burst.appendWord(source, at: (i & 31) + 4)
            for _ in 0..<8 { checksum += Int(burst.removeFirst()) }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(checksum == 37_998_976)
        print("BURST BENCH \(sample): \(elapsed) s checksum \(checksum)")
    }
}
