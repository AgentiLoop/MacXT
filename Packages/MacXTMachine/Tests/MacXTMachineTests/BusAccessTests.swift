import Foundation
import NeXTBoardFacts
import Testing
@testable import MacXTMachine

// An access of any width goes by one path (BusAccess.swift, CLEANROOM_SPEC.md 3.2.3, 3.2.4):
// what nobody takes whole is made in halves, the upper first.

private let rom = Data((0..<0x2_0000).map { UInt8(truncatingIfNeeded: $0 &* 37 ^ $0 >> 7) })

@Test(arguments: MachineType.allCases)
func romRepeatsAcrossBothSixteenMegabyteWindows(type: MachineType) throws {
    var bus = try NeXTBus(rom: rom, machine: type)
    for address: UInt32 in [0x0002_0000, 0x00FF_FFFC, 0x0102_0000, 0x01FF_FFFC, 0x0001_FFFE] {
        var expected: UInt32 = 0
        for lane in 0..<UInt32(4) {
            expected = expected << 8 | UInt32(rom[Int((address + lane) & 0x1_FFFF)])
        }
        let actual = try bus.longRead(at: address)
        #expect(actual == expected)
    }
}

private func answer<T: FixedWidthInteger>(_ body: () throws -> T) -> String {
    do { return String(try body(), radix: 16) } catch { return "\(error)" }
}

@Test(arguments: MachineType.allCases)
func aWideReadIsItsBytesAcrossEveryEdgeOfMemory(type: MachineType) throws {
    let small = type.isTurbo || type.isColor ? 2 : 1
    for banks in [nil, [small, 0, small, 0]] {
        var bus = try NeXTBus(rom: rom, machine: type, ramBankMegabytes: banks)
        for index in stride(from: 0, to: bus.video.count, by: 5) { bus.video[index] = UInt8(truncatingIfNeeded: index >> 3) }
        let window = UInt32(bus.ramBanks.windowBytes), bank = UInt32(small) << 20
        for offset in [0, bank, window, window + bank, 2 * window, 3 * window] {
            for lane in 0..<UInt32(8) { try bus.writeByte(UInt8(0x10 + lane), at: NeXTBus.ramBase &+ offset &+ lane &- (offset == 0 ? 0 : 4)) }
        }
        let video = type.facts.videoAddress, videoEnd = video + UInt32(bus.video.count)
        let edges = [0x2_0000, 0x0100_0000, 0x0102_0000, NeXTBus.ramBase, NeXTBus.ramBase + bank, NeXTBus.ramBase + window,
                     NeXTBus.ramBase + 2 * window, NeXTBus.ramBase + 4 * window, video, videoEnd]
        for edge in edges {
            for address in edge - 5...edge + 4 {
                let bytes = (0..<UInt32(4)).map { lane in answer { try bus.readByte(at: address + lane) } }
                let values = bytes.map { UInt32($0, radix: 16) }
                for width in [2, 4] {
                    let read = width == 2 ? answer { try bus.readWord(at: address) } : answer { try bus.longRead(at: address) }
                    // The first byte that nobody answers is what the whole access reports.
                    let expected = zip(bytes, values).prefix(width).first { $0.1 == nil }?.0
                        ?? String(values.prefix(width).reduce(0) { $0 << 8 | $1! }, radix: 16)
                    #expect(read == expected, "\(width) bytes at \(String(address, radix: 16)), banks \(String(describing: banks))")
                }
            }
        }
    }
}

@Test func aWideWriteThatFailsHalfwayHasMadeItsUpperHalf() throws {
    // The last word of video memory, and the address after it, where nobody answers.
    var bus = try NeXTBus(rom: rom, machine: .colorStation)
    let end = type(of: bus).videoEnd(of: bus)
    #expect(throws: (any Error).self) { try bus.writeLong(0x1234_5678, at: end - 2) }
    #expect(try bus.readWord(at: end - 2) == 0x1234)
    // ROM takes nothing, and says so of the first byte.
    #expect(throws: MachineError.self) { try bus.writeLong(0, at: 0x0100_0000) }
}

private extension NeXTBus {
    static func videoEnd(of bus: NeXTBus) -> UInt32 { bus.videoWindow.first + bus.videoWindow.bytes }
}

/// The diagnostic observer hears of an access to a register once, at its own width, and of
/// memory never.
@Test func registerAccessesAreReportedWholeAndMemoryIsNot() throws {
    var bus = try NeXTBus(rom: rom)
    var seen: [String] = []
    bus.registerAccessObserver = { seen.append("\($0.isWrite ? "write" : "read") \($0.byteCount) \(String($0.address, radix: 16)) \(String($0.value, radix: 16)) \($0.failed)") }
    bus.registerAccessContext = (pc: 0x100, instruction: 1)
    try bus.writeLong(0x2000_0000, at: 0x0200_7800)
    #expect(try bus.longRead(at: 0x0210_7800) == 0x2000_0000)
    try bus.writeLong(1, at: 0x0400_0000)
    _ = try bus.longRead(at: 0x0400_0002)
    _ = try bus.longRead(at: 0x0B00_0000)
    #expect(throws: (any Error).self) { try bus.writeWord(0, at: 0x0202_FFF0) }
    #expect(seen == ["write 4 2007800 20000000 false", "read 4 2107800 20000000 false", "write 2 202fff0 0 true"])
    #expect(bus.registerAccessContext != nil)
}
