import Foundation
import Testing
@testable import NeXTDMA

@Test func scsiReceiveWordBoundariesAndResiduals() throws {
    for offset in stride(from: 0, through: 12, by: 4) {
        for size in [0, 1, 3, 4, 7, 8, 11, 12, 15, 16, 19, 32, 48] {
            for limit in [16, 32] {
                var dma = DMAController(), interrupts: UInt32 = 0x4000
                var ram = [UInt8](repeating: 0xAA, count: size)
                let snapshot = ram
                try dma.writeLong(DMAController.ramBase + UInt32(offset), channel: 0, register: .initial, interrupts: &interrupts)
                try dma.writeLong(DMAController.ramBase + UInt32(limit), channel: 0, register: .current(1), interrupts: &interrupts)
                try dma.writeLong(0x0005_0000, channel: 0, register: .csr, interrupts: &interrupts)
                let count = 16 - offset
                var supplied = 0
                #expect(try dma.scsiReceive(nextByte: {
                    guard supplied < count else { return nil }
                    defer { supplied += 1 }
                    return UInt8(supplied + 1)
                }, ram: &ram, interrupts: &interrupts))
                let moved = min(count, max(0, size - offset) / 4 * 4)
                var expected = snapshot
                for i in 0..<moved { expected[offset + i] = UInt8(i + 1) }
                #expect(ram == expected)
                #expect(snapshot == [UInt8](repeating: 0xAA, count: size))
                #expect(dma.readLong(channel: 0, register: .current(0)) == DMAController.ramBase + UInt32(offset + moved))
                let fault = moved < count
                let complete = fault || offset + moved == limit
                #expect(dma.readLong(channel: 0, register: .csr) == (fault ? 0x1800_0000 : complete ? 0x0800_0000 : 0x0100_0000))
                #expect(interrupts == 0x4000 | (complete ? DMAController.scsiInterrupt : 0))
                var saved = dma
                #expect(saved.scsi.count == count - moved)
                for i in moved..<count { #expect(saved.scsi.removeFirst() == UInt8(i + 1)) }
                #expect(dma.scsi.count == count - moved)
            }
        }
    }
}

@Test func floppyReceiveWordBoundaries() throws {
    for size in 0...36 {
        var dma = DMAController(), interrupts: UInt32 = 0
        var ram = [UInt8](repeating: 0xAA, count: size)
        try dma.writeLong(DMAController.ramBase, channel: 0, register: .initial, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 32, channel: 0, register: .current(1), interrupts: &interrupts)
        try dma.writeLong(0x0005_0000, channel: 0, register: .csr, interrupts: &interrupts)
        var supplied = 0
        try dma.floppyToMemory(nextByte: {
            guard supplied < 32 else { return nil }
            defer { supplied += 1 }
            return UInt8(supplied + 1)
        }, ram: &ram, interrupts: &interrupts)
        let moved = min(32, size / 4 * 4)
        #expect(Array(ram.prefix(moved)) == (0..<moved).map { UInt8($0 + 1) })
        #expect(ram.dropFirst(moved).allSatisfy { $0 == 0xAA })
        #expect(dma.readLong(channel: 0, register: .current(0)) == DMAController.ramBase + UInt32(moved))
        #expect(dma.readLong(channel: 0, register: .csr) == (size < 32 ? 0x1800_0000 : 0x0800_0000))
        #expect(interrupts == DMAController.scsiInterrupt)
        for i in moved..<supplied { #expect(dma.scsi.removeFirst() == UInt8(i + 1)) }
        #expect(dma.scsi.isEmpty)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DMA_RECEIVE_BENCHMARK"] == "1"))
func scsiReceiveBulkBenchmark() throws {
    let count = 1_048_576
    let expected = (0..<count).map { UInt8(truncatingIfNeeded: $0) }
    for budget in [1, 64, 128] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var dma = DMAController(), interrupts: UInt32 = 0
            dma.scsiBurstsPerService = budget
            var ram = [UInt8](repeating: 0, count: count)
            try dma.writeLong(DMAController.ramBase, channel: 0, register: .initial, interrupts: &interrupts)
            try dma.writeLong(DMAController.ramBase + UInt32(count), channel: 0, register: .current(1), interrupts: &interrupts)
            try dma.writeLong(0x0005_0000, channel: 0, register: .csr, interrupts: &interrupts)
            var supplied = 0
            let start = ProcessInfo.processInfo.systemUptime
            while supplied < count {
                _ = try dma.scsiReceive(nextByte: {
                    guard supplied < count else { return nil }
                    defer { supplied += 1 }
                    return UInt8(truncatingIfNeeded: supplied)
                }, ram: &ram, interrupts: &interrupts)
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(ram == expected)
            #expect(dma.scsi.isEmpty)
            #expect(dma.readLong(channel: 0, register: .current(0)) == DMAController.ramBase + UInt32(count))
            #expect(dma.readLong(channel: 0, register: .csr) == 0x0800_0000)
            #expect(interrupts == DMAController.scsiInterrupt)
            if sample != 0 { samples.append(elapsed) }
        }
        print("DMA RECEIVE budget=\(budget) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
