import Foundation
import Testing
@testable import MacXTMachine

struct BankedBoardClockTests {
    private func load(_ bus: inout NeXTBus, code: Int, clock: Int, slot: Int) throws {
        let address = NeXTBus.ramBase + UInt32(clock)
        let instructions: [UInt8] = [0x0A, 0x40, 0, 4, 0x41, 0xF9, 4, 1, 0, 0, 0x13, 0xF0, 0x0C, 3]
            + (0..<4).map { UInt8(truncatingIfNeeded: address >> (24 - 8 * $0)) }
        let speed = UInt8(bus.facts.boardMHz)
        let machineSlot: [UInt8] = [0, 0, 0, 1, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 0, 1]
            + [UInt8](repeating: 0, count: 15) + [speed]
        for (start, bytes) in [(code, instructions), (slot, machineSlot), (clock, [speed])] {
            for (index, byte) in bytes.enumerated() {
                try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(start + index))
            }
        }
    }

    @Test(arguments: [0, 1, 2])
    func mirrorsAndCrossings(kind: Int) throws {
        let mirror = 0x10_0000
        let code = kind == 1 ? mirror - 8 : 0x12340
        let slot = kind == 2 ? mirror - 16 : 0xA0000
        let clock = mirror + 0x98765
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                              ramBankMegabytes: [1, 0, 0, 0])
        bus.reportBoardClock()
        try load(&bus, code: code, clock: clock, slot: slot)
        let version = bus.codeVersion(at: NeXTBus.ramBase)
        bus.reportBoardClock()
        #expect(try bus.readByte(at: NeXTBus.ramBase + UInt32(clock)) == 50)
        #expect(try bus.readByte(at: NeXTBus.ramBase + UInt32(slot + 31)) == 50)
        #expect(bus.ram[clock] == 0)
        #expect(bus.codeVersion(at: NeXTBus.ramBase) != version)
        let patchedVersion = bus.codeVersion(at: NeXTBus.ramBase)
        bus.reportBoardClock()
        #expect(bus.codeVersion(at: NeXTBus.ramBase) == patchedVersion)
        try load(&bus, code: code, clock: clock, slot: slot)
        bus.reportBoardClock()
        #expect(try bus.readByte(at: NeXTBus.ramBase + UInt32(clock)) == 50)
        #expect(try bus.readByte(at: NeXTBus.ramBase + UInt32(slot + 31)) == 50)
    }

    @Test(arguments: MachineType.allCases, [false, true])
    func populatedAndEmptyBanks(board: MachineType, empty: Bool) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                              machine: board, ramBankMegabytes: empty ? [0, 0, 0, 0] : nil)
        if empty {
            var populated = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060, machine: board)
            try load(&populated, code: 0x12340, clock: 0x98765, slot: 0xA0000)
            bus.ram = populated.ram
        } else {
            try load(&bus, code: 0x12340, clock: 0x98765, slot: 0xA0000)
        }
        let epoch = bus.ramEpoch
        bus.reportBoardClock()
        #expect(bus.ram[0x98765] == UInt8(empty ? bus.facts.boardMHz : bus.cpuFrequencyMHz))
        #expect(bus.ram[0xA001F] == UInt8(empty ? bus.facts.boardMHz : bus.cpuFrequencyMHz))
        #expect((bus.ramEpoch == epoch) == empty)
        let patchedEpoch = bus.ramEpoch
        bus.reportBoardClock()
        #expect(bus.ramEpoch == patchedEpoch)
    }
}
