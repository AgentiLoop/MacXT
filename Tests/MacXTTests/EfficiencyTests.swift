import NeXTDMA
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test func ethernetBulkTransfersMatchBytewiseReference() throws {
    let base = NeXTBus.ramBase
    let original = (0..<256).map { UInt8(truncatingIfNeeded: $0) }
    let packet = (0..<64).map { UInt8(truncatingIfNeeded: $0 * 7) }
    for turbo in [false, true] {
        for chained in [false, true] {
            for start in [-16, 0, 16, 240, 256] {
                for end in [0, 32, 256, 272] {
                    for initialPosition in [0, 3, 64] {
                        var dma = DMAController()
                        dma.turbo = turbo
                        var interrupts: UInt32 = 0
                        let next = UInt32(Int(base) + start), limit = base + UInt32(end)
                        for (index, value) in [next, limit, base + 32, base + 64].enumerated() {
                            try dma.writeLong(value, channel: 8, register: .current(index), interrupts: &interrupts)
                        }
                        try dma.writeLong(chained ? 0x0003_0000 : 0x0001_0000, channel: 8,
                                          register: .csr, interrupts: &interrupts)
                        var expected = original, expectedNext = next, expectedPosition = initialPosition
                        var fault = next > limit
                        while expectedNext < limit && expectedPosition < packet.count {
                            let index = Int(expectedNext) - Int(base)
                            guard expected.indices.contains(index) else { fault = true; break }
                            expected[index] = packet[expectedPosition]
                            expectedPosition += 1
                            expectedNext += 1
                        }
                        let finished = !fault && expectedPosition == packet.count
                        let savedLimit = finished ? expectedNext : 0
                        let nibble = turbo && finished ? UInt8(expectedNext % 16) : 0
                        if turbo && finished && !chained {
                            expectedNext -= expectedNext % 16
                            if expectedNext < limit { expectedNext += 16 }
                        }
                        if finished { expectedNext |= 0x4000_0000 }
                        if chained && !fault { expectedNext = base + 32 }
                        let expectedCSR: UInt32 = 0x0800_0000 | (fault ? 0x1000_0000 : 0)
                            | (chained ? (fault ? 0x0200_0000 : 0x0100_0000) : 0)
                        var ram = original, position = initialPosition
                        try dma.ethernetReceive(packet, position: &position, endOfChain: true,
                                                ram: &ram, interrupts: &interrupts)
                        #expect(ram == expected)
                        #expect(position == expectedPosition)
                        #expect(dma.longRead(channel: 8, register: .current(0)) == expectedNext)
                        #expect(dma.longRead(channel: 8, register: .saved(1)) == savedLimit)
                        #expect(dma.longRead(channel: 8, register: .csr) == expectedCSR)
                        #expect(dma.rxNibble == nibble)
                        #expect(interrupts == 0x0800_0000)
                    }
                    for prefixCount in [0, 65_530, 65_536] {
                        var dma = DMAController()
                        dma.turbo = turbo
                        var interrupts: UInt32 = 0
                        let next = UInt32(Int(base) + start), limit = base + UInt32(end)
                        for (index, value) in [next, limit | 0x8000_0000, base + 32, base + 64].enumerated() {
                            try dma.writeLong(value, channel: 7, register: .current(index), interrupts: &interrupts)
                        }
                        try dma.writeLong(chained ? 0x0003_0000 : 0x0001_0000, channel: 7,
                                          register: .csr, interrupts: &interrupts)
                        var expected = [UInt8](repeating: 0xA5, count: prefixCount)
                        var expectedNext = next, fault = next > limit
                        while expectedNext < limit && expected.count < 65_536 {
                            let index = Int(expectedNext) - Int(base)
                            guard original.indices.contains(index) else { fault = true; break }
                            expected.append(original[index])
                            expectedNext += 1
                        }
                        fault = fault || expectedNext < limit
                        if chained && !fault { expectedNext = base + 32 }
                        let expectedCSR: UInt32 = 0x0800_0000 | (fault ? 0x1000_0000 : 0)
                            | (chained ? (fault ? 0x0200_0000 : 0x0100_0000) : 0)
                        var actual = [UInt8](repeating: 0xA5, count: prefixCount)
                        #expect(dma.ethernetTransmit(into: &actual, ram: original, interrupts: &interrupts) == !fault)
                        #expect(actual == expected)
                        #expect(dma.longRead(channel: 7, register: .current(0)) == expectedNext)
                        #expect(dma.longRead(channel: 7, register: .csr) == expectedCSR)
                        #expect(interrupts == 0x1000_0000)
                    }
                }
            }
        }
    }
}

@Test func mouseStepsMatchExhaustiveSearch() {
    func reference(_ x: Int, _ y: Int) -> (dx: Int, dy: Int, factor: Int) {
        func size(_ dx: Int, _ dy: Int) -> Int { max(dx, dy) + min(dx, dy) / 2 }
        var best = (dx: 0, dy: 0, factor: 1)
        let far = (dx: min(63, abs(x) / 10), dy: min(63, abs(y) / 10))
        if size(far.dx, far.dy) >= 7 { best = (far.dx, far.dy, 10) }
        for (limit, factor) in [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)] {
            for dx in 0...min(limit, abs(x) / factor) {
                for dy in 0...min(limit, abs(y) / factor) where size(dx, dy) == limit
                    && (dx + dy) * factor > (best.dx + best.dy) * best.factor {
                    best = (dx, dy, factor)
                }
            }
        }
        return (best.dx * x.signum(), best.dy * y.signum(), best.factor)
    }
    let coordinates = Array(-100...100) + [-10000, -640, -630, -629, 629, 630, 640, 10000]
    for x in coordinates {
        for y in coordinates {
            let expected = reference(x, y)
            let actual = NeXTMachine.mouseStep(toward: x, y)
            #expect(actual.dx == expected.dx && actual.dy == expected.dy && actual.factor == expected.factor)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_MOUSE_BENCH"] == "1"))
func mouseStepBenchmark() {
    let start = ProcessInfo.processInfo.systemUptime
    var checksum = 0
    for index in 0..<1_000_000 {
        let step = NeXTMachine.mouseStep(toward: index % 401 - 200, index % 307 - 153)
        checksum &+= step.dx &* 31 &+ step.dy &* 7 &+ step.factor
    }
    print("MOUSE STEP: \(ProcessInfo.processInfo.systemUptime - start)s, checksum \(checksum)")
}
