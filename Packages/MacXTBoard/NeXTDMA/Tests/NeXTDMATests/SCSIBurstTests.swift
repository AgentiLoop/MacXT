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

@Test func scsiReceivePreservesPartialBurstsAndMemoryFaults() throws {
    for size in [0, 2, 4, 6, 12, 16, 32] {
        var dma = DMAController(), interrupts: UInt32 = 0
        var ram = [UInt8](repeating: 0xAA, count: size)
        try dma.writeLong(DMAController.ramBase, channel: 0, register: .initial, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 16, channel: 0, register: .current(1), interrupts: &interrupts)
        try dma.writeLong(0x0005_0000, channel: 0, register: .csr, interrupts: &interrupts)
        var supplied = 0
        #expect(try !dma.scsiReceive(nextByte: {
            guard supplied < 7 else { return nil }
            defer { supplied += 1 }
            return UInt8(supplied)
        }, ram: &ram, interrupts: &interrupts))
        #expect(ram == [UInt8](repeating: 0xAA, count: size))
        #expect(try dma.scsiReceive(nextByte: {
            guard supplied < 16 else { return nil }
            defer { supplied += 1 }
            return UInt8(supplied)
        }, ram: &ram, interrupts: &interrupts))
        let transferred = min(size & ~3, 16)
        #expect(Array(ram.prefix(transferred)) == (0..<transferred).map { UInt8($0) })
        #expect(ram.dropFirst(transferred).allSatisfy { $0 == 0xAA })
        #expect(dma.readLong(channel: 0, register: .current(0)) == DMAController.ramBase + UInt32(transferred))
        #expect(dma.readLong(channel: 0, register: .csr) == (size < 16 ? 0x1800_0000 : 0x0800_0000))
        #expect(interrupts == DMAController.scsiInterrupt)
    }
}

@Test func scsiBurstChainingAndBackpressureMatchBytes() throws {
    for budget in [1, 64, 128] {
        var dma = DMAController(), interrupts: UInt32 = 0
        dma.scsiBurstsPerService = budget
        var ram = [UInt8](repeating: 0, count: 32)
        for (index, offset) in [0, 16, 16, 32].enumerated() {
            try dma.writeLong(DMAController.ramBase + UInt32(offset), channel: 0, register: .current(index), interrupts: &interrupts)
        }
        try dma.writeLong(0x0007_0000, channel: 0, register: .csr, interrupts: &interrupts)
        var supplied = 0
        for _ in 0..<2 {
            _ = try dma.scsiReceive(nextByte: {
                guard supplied < 32 else { return nil }
                defer { supplied += 1 }
                return UInt8(supplied)
            }, ram: &ram, interrupts: &interrupts)
        }
        #expect(ram == (0..<32).map { UInt8($0) })
        #expect(dma.readLong(channel: 0, register: .csr) == 0x0800_0000)
        try dma.writeLong(DMAController.ramBase, channel: 0, register: .initial, interrupts: &interrupts)
        try dma.writeLong(0x0011_0000, channel: 0, register: .csr, interrupts: &interrupts)
        var received: [UInt8] = []
        for _ in 0..<16 {
            var allowance = 3
            _ = try dma.scsiSend(accept: {
                guard allowance > 0 else { return false }
                allowance -= 1
                received.append($0)
                return true
            }, ram: ram, interrupts: &interrupts)
            // A filled final burst can remain buffered after the limit disabled DMA.
            if received.count < 32 { try dma.writeLong(0x0001_0000, channel: 0, register: .csr, interrupts: &interrupts) }
        }
        #expect(received == ram)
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
