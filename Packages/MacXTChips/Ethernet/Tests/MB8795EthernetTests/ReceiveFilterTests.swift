import Foundation
import Testing
import MB8795Ethernet

private final class FilterNetwork: NetworkAttachment, @unchecked Sendable {
    let frame: [UInt8]
    var remaining: Int
    init(_ frame: [UInt8], count: Int = 1) { self.frame = frame; remaining = count }
    func transmit(_ frame: [UInt8]) {}
    func receive() -> [UInt8]? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return frame
    }
}

private struct FilterDMA: EthernetDMA {
    var receiveChannelAwaitsItsDriver: Bool { false }
    var txFault: Bool { false }
    var frames = 0
    var bytes = 0
    var last: [UInt8] = []
    mutating func ethernetReceive(_ input: [UInt8], position: inout Int,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws {
        frames += 1
        bytes += input.count
        last = input
        position = input.count
    }
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? { nil }
}

private func configured(turbo: Bool, mode: UInt8, node: [UInt8], network: FilterNetwork) -> Ethernet {
    var chip = Ethernet(), interrupts: UInt32 = 0
    chip.turbo = turbo
    chip.network = network
    chip.megabitsPerSecond = 1000
    chip.writeByte(4, at: 0x02006004, interrupts: &interrupts)
    chip.writeByte(mode, at: 0x02006005, interrupts: &interrupts)
    chip.writeByte(0x80, at: 0x02006003, interrupts: &interrupts)
    for i in 0..<6 { chip.writeByte(node[i], at: 0x02006008 + UInt32(i), interrupts: &interrupts) }
    chip.writeByte(0, at: 0x02006006, interrupts: &interrupts)
    return chip
}

// Fujitsu's data sheet, Receive Mode: bits 1-0 are the address match mode, bit 4 reduces
// the node address match to five bytes. The turbo boards' controller differs in mode 1, which
// takes every frame: NEXTSTEP's kernel writes it $A1 where it writes the MB8795B 3, and $A2
// where it writes 1 or 2 (`_encontrol`); NeXT's ROM writes $82.
private func accepted(_ frame: [UInt8], node: [UInt8], mode: UInt8, turbo: Bool) -> Bool {
    guard frame.count >= 6 else { return false }
    let broadcast = (0..<6).allSatisfy { frame[$0] == 255 }
    let own = (0..<(mode & 16 != 0 ? 5 : 6)).allSatisfy { frame[$0] == node[$0] }
    let multicast = frame[0] & 1 != 0
    switch mode & 3 {
    case 0: return false
    case 1: return turbo || broadcast || own || (multicast && frame[0] & 254 == node[0] && frame[1] == node[1] && frame[2] == node[2])
    case 2: return broadcast || own || multicast
    default: return true
    }
}

// What NeXT's kernel asks of each controller, by the bytes it writes: every frame, and back.
@Test func theKernelsModesForEveryFrameAndBack() throws {
    let node: [UInt8] = [0, 0, 0x0F, 1, 2, 3], stranger: [UInt8] = [0, 0, 0x0F, 9, 9, 9] + [UInt8](repeating: 0, count: 54)
    for (turbo, everyFrame, ownFrames): (Bool, UInt8, UInt8) in [(false, 3, 1), (false, 3, 2), (true, 0xA1, 0xA2)] {
        for (mode, taken) in [(everyFrame, 1), (ownFrames, 0)] {
            var chip = configured(turbo: turbo, mode: mode, node: node, network: FilterNetwork(stranger))
            var dma = FilterDMA(), ram: [UInt8] = [], interrupts: UInt32 = 0
            _ = try chip.attend(link: .network, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
            #expect(dma.frames == taken)
        }
    }
}

@Test func receiveFilterMatchesAllModesAndDestinationLanes() throws {
    for node: [UInt8] in [[2, 17, 34, 51, 68, 85], [3, 17, 34, 51, 68, 85]] {
        var frames = (0..<6).map { Array(node.prefix($0)) }
        frames += [node, [UInt8](repeating: 255, count: 6), [3, 17, 34, 9, 8, 7], [5, 99, 88, 9, 8, 7]]
        for lane in 0..<6 {
            var frame = node
            frame[lane] ^= 0x80
            frames.append(frame)
        }
        frames += [node + [UInt8](repeating: 42, count: 54), node + [UInt8](repeating: 91, count: 1494)]
        for turbo in [false, true] {
            for mode in UInt8.min...UInt8.max {
                for frame in frames {
                    let network = FilterNetwork(frame)
                    var chip = configured(turbo: turbo, mode: mode, node: node, network: network)
                    var dma = FilterDMA(), ram: [UInt8] = [], interrupts: UInt32 = 0x40000000
                    let delay = try chip.attend(link: .network, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
                    let wanted = accepted(frame, node: node, mode: mode, turbo: turbo)
                    #expect(dma.frames == (wanted ? 1 : 0))
                    #expect(interrupts == 0x40000000 | (wanted ? Ethernet.rxIRQ : 0))
                    #expect(delay == Ethernet.hostNetworkLookInterval)
                    #expect(network.remaining == 0)
                    if wanted {
                        // Exact CRC vectors are checked in EthernetTests; retain the filter's
                        // payload, padding and total-length checks without assuming a zero CRC.
                        let padded = frame + [UInt8](repeating: 0, count: max(0, 60 - frame.count))
                        #expect(dma.last.count == padded.count + 4)
                        #expect(dma.last.dropLast(4).elementsEqual(padded))
                    }
                }
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ETHERNET_FILTER_BENCHMARK"] == "1"))
func receiveFilterBenchmark() throws {
    let node: [UInt8] = [2, 17, 34, 51, 68, 85]
    for turbo in [false, true] {
        for mode: UInt8 in (turbo ? [0, 0x81, 0x82] : [0, 3, 1]) {
            let frame = node + [UInt8](repeating: 42, count: 54)
            var samples: [Double] = []
            for _ in 0..<7 {
                let network = FilterNetwork(frame, count: 100_000)
                var chip = configured(turbo: turbo, mode: mode, node: node, network: network)
                var dma = FilterDMA(), ram: [UInt8] = [], interrupts: UInt32 = 0
                let start = ProcessInfo.processInfo.systemUptime
                var now: UInt64 = 0
                while network.remaining > 0 || dma.frames < (mode == 0 ? 0 : 100_000) && now < 1_000_000_000 {
                    now += UInt64(try chip.attend(link: .network, now: now, dma: &dma, ram: &ram, interrupts: &interrupts))
                }
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                #expect(dma.frames == (mode == 0 ? 0 : 100_000))
                #expect(dma.bytes == (mode == 0 ? 0 : 6_400_000))
                #expect(dma.last == (mode == 0 ? [] : frame + [0xC0, 0x6C, 0x55, 0xEA])) // Python zlib.crc32 fixture
            }
            print("ETH FILTER turbo \(turbo) mode \(mode) samples_ms \(samples) median_ms \(samples.sorted()[3])")
        }
    }
}
