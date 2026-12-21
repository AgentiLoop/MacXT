import Foundation
import MC68HC68T1Clock
import Testing
@testable import MacXTMachine

@Suite(.serialized)
struct BankedMachineTests {
    private func rom() -> Data {
        var bytes = Data(repeating: 0, count: 0x1_0000)
        bytes.replaceSubrange(0..<8, with: [0x04, 0x00, 0x10, 0x00, 0, 0, 0, 0x20])
        bytes.replaceSubrange(0x20..<0x24, with: [0x4E, 0x72, 0x27, 0x00])
        return bytes
    }

    private func layout(_ board: MachineType) -> [Int] {
        board.isTurbo ? [8, 0, 2, 32] : board.isColor ? [2, 0, 8, 2] : [4, 0, 1, 16]
    }

    private func memoryCode(_ bytes: [UInt8]) -> UInt16 {
        UInt16(bytes[10]) << 8 | UInt16(bytes[11])
    }

    private func checksum(_ bytes: [UInt8]) -> UInt32 {
        var sum = stride(from: 0, to: 32, by: 2).reduce(UInt32(0)) {
            $0 + UInt32(bytes[$1]) * 256 + UInt32(bytes[$1 + 1])
        }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return sum
    }

    @Test(arguments: MachineType.allCases)
    func defaultsRemainUnchanged(board: MachineType) throws {
        let machine = try NeXTMachine(rom: rom(), model: .m68040, machine: board)
        #expect(machine.mainMemoryBytes == board.facts.mainMemoryBytes)
        #expect(machine.ramBankMegabytes == Array(repeating: board.facts.mainMemoryBytes / (4 << 20), count: 4))
        #expect(machine.clockRAM == RTCSerial(memoryCode: board.facts.memoryCode).clockRAM)
        let explicit = try NeXTMachine(rom: rom(), model: .m68040, machine: board,
                                       ramBankMegabytes: machine.ramBankMegabytes)
        #expect(explicit.clockRAM == machine.clockRAM)
        #expect(explicit.bus.ramBanks.isFull)
    }

    @Test(arguments: MachineType.allCases)
    func customLayoutReportsInstalledMemoryAndNVRAM(board: MachineType) throws {
        let banks = layout(board)
        let machine = try NeXTMachine(rom: rom(), model: .m68040, machine: board, ramBankMegabytes: banks)
        #expect(machine.ramBankMegabytes == banks)
        #expect(machine.mainMemoryBytes == banks.reduce(0, +) << 20)
        #expect(machine.bus.ramBytes.count == board.facts.mainMemoryBytes)
        let expected: UInt16 = board.isTurbo ? 0x02C2 : board.isColor ? 0xD442 : 0xDBC6
        #expect(memoryCode(machine.clockRAM) == expected)
        #expect(checksum(machine.clockRAM) == 0xFFFF)
        #expect(machine.bootCommand == "sd")
        #expect(machine.verboseBoot)
        #expect(machine.clockRAM[14] == 0x09)
        let address = NeXTBus.ramBase + UInt32(banks[0] << 20) + 0x100
        try machine.bus.writeLong(0x1234_5678, at: address)
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase + 0x100) == 0x1234_5678)
        let saved = machine.clockRAM
        try machine.reset()
        #expect(machine.clockRAM == saved)
        #expect(machine.ramBankMegabytes == banks)
        #expect(machine.mainMemoryBytes == banks.reduce(0, +) << 20)
        #expect(try machine.bus.longRead(at: address) == 0x1234_5678)
    }

    @Test(arguments: MachineType.allCases)
    func emptyLayoutReportsNoInstalledMemory(board: MachineType) throws {
        let machine = try NeXTMachine(rom: rom(), model: .m68040, machine: board, ramBankMegabytes: [0, 0, 0, 0])
        #expect(machine.mainMemoryBytes == 0)
        #expect(memoryCode(machine.clockRAM) == 0)
        #expect(checksum(machine.clockRAM) == 0xFFFF)
        try machine.bus.writeLong(0x1234_5678, at: NeXTBus.ramBase)
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == NeXTBus.ramBase)
    }

    @Test func turboOverrideUsesTurboGeometry() throws {
        let machine = try NeXTMachine(rom: rom(), model: .m68040, machine: .cube, turbo: true,
                                     ramBankMegabytes: [32, 8, 2, 0])
        #expect(machine.turbo)
        #expect(machine.mainMemoryBytes == 42 << 20)
        #expect(memoryCode(machine.clockRAM) == 0x00D1)
        #expect(checksum(machine.clockRAM) == 0xFFFF)
    }

    @Test(arguments: MachineType.allCases)
    func invalidLayoutsAreRejected(board: MachineType) {
        for banks in [[], [0], [0, 0, 0], [0, 0, 0, 0, 0], [-1, 0, 0, 0], [3, 0, 0, 0], [Int.max, 0, 0, 0]] {
            #expect(throws: (any Error).self) {
                _ = try NeXTMachine(rom: rom(), model: .m68040, machine: board, ramBankMegabytes: banks)
            }
        }
    }

    @Test func restoredNVRAMRemainsGuestOwned() throws {
        let machine = try NeXTMachine(rom: rom(), model: .m68040, ramBankMegabytes: [4, 0, 0, 0])
        let saved = RTCSerial(memoryCode: 0xFB6D).clockRAM
        machine.clockRAM = saved
        try machine.reset()
        #expect(machine.clockRAM == saved)
        #expect(machine.mainMemoryBytes == 4 << 20)
        #expect(machine.ramBankMegabytes == [4, 0, 0, 0])
    }
}
