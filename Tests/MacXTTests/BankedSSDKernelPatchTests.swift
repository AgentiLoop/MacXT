import Foundation
import PVBlock
import Testing
@testable import GuestPatches
@testable import MacXTMachine

@Suite(.serialized) struct BankedSSDKernelPatchTests {
    private let original = Array(repeating: UInt8(0xA5), count: 532)
    private let replacement = (0..<306).map { UInt8($0 % 251) }
    private let strategy = 0x0400_8000

    private func patch(donor: Int, slot: Int) -> SSDKernelPatch {
        SSDKernelPatch(ready: [0x1000..<0x1100], donor: donor..<donor + original.count,
                       original: original, replacement: replacement, strategySlot: slot,
                       strategyAddress: strategy, driverAddress: Int(NeXTBus.ramBase) + donor,
                       ramBase: Int(NeXTBus.ramBase))
    }

    private func withBus(_ board: MachineType, banks: [Int]?, _ body: (inout NeXTBus) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-banked-ssd-\(UUID().uuidString).img")
        try Data(repeating: 0, count: 4096).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 65536), machine: board, ramBankMegabytes: banks)
        bus.pvBlock = try PVBlockDevice(url: url)
        try body(&bus)
    }

    private func load(_ bus: inout NeXTBus, donor: Int, slot: Int) throws {
        for (offset, byte) in original.enumerated() {
            try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(donor + offset))
        }
        try bus.writeLong(UInt32(strategy), at: NeXTBus.ramBase + UInt32(slot))
    }

    @Test(arguments: MachineType.allCases)
    func mirrorsBoundariesAndDefaults(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        for banks in [nil, [small, small, 0, 0]] as [[Int]?] {
            try withBus(board, banks: banks) { bus in
                let mirror = small << 20, window = bus.ramBanks.windowBytes
                let locations = banks == nil ? [(0x2000, 0x4000)] :
                    [(mirror + 0x2000, mirror + 0x4000), (mirror - 128, 0x4000),
                     (window - 128, 0x4000), (0x2000, mirror - 2), (0x2000, window - 2)]
                for (donor, slot) in locations {
                    try load(&bus, donor: donor, slot: slot)
                    var patch = patch(donor: donor, slot: slot)
                    let version = bus.codeVersion(at: NeXTBus.ramBase + UInt32(donor))
                    let snapshot = bus.ramBytes
                    try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: true, bus: &bus)
                    #expect(patch.installed)
                    #expect(bus.codeVersion(at: NeXTBus.ramBase + UInt32(donor)) != version)
                    let bytes = try (0..<original.count).map { try bus.readByte(at: NeXTBus.ramBase + UInt32(donor + $0)) }
                    #expect(bytes == replacement + original.dropFirst(replacement.count))
                    #expect(try bus.longRead(at: NeXTBus.ramBase + UInt32(slot)) == NeXTBus.ramBase + UInt32(donor))
                    for offset in donor..<donor + original.count where bus.ramBanks.index(offset: offset) != offset {
                        #expect(bus.ramBytes[offset] == snapshot[offset])
                    }
                    let epoch = bus.ramEpoch
                    try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: true, bus: &bus)
                    #expect(bus.ramEpoch == epoch)
                    patch.reset()
                    #expect(!patch.installed)
                    try load(&bus, donor: donor, slot: slot)
                    try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: true, bus: &bus)
                    #expect(patch.installed)
                }
            }
        }
    }

    @Test(arguments: MachineType.allCases)
    func missingMemoryAndMismatchAreAtomic(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        try withBus(board, banks: [small, 0, small, 0]) { bus in
            let window = bus.ramBanks.windowBytes
            for (donor, slot) in [(window + 100, 0x4000), (window - 128, 0x4000),
                                  (0x2000, window - 2), (0x2000, window + 100), (0x2000, 0x4000)] {
                try load(&bus, donor: donor, slot: slot)
                // Even matching bytes in absent backing storage must not authorize installation.
                for (offset, byte) in original.enumerated() where bus.ramBanks.index(offset: donor + offset) == nil {
                    bus.ram[donor + offset] = byte
                }
                for offset in 0..<4 where bus.ramBanks.index(offset: slot + offset) == nil {
                    bus.ram[slot + offset] = UInt8(truncatingIfNeeded: strategy >> (24 - offset * 8))
                }
                if slot == 0x4000 && donor == 0x2000 { try bus.writeByte(0, at: NeXTBus.ramBase + UInt32(donor)) }
                var patch = patch(donor: donor, slot: slot)
                let snapshot = bus.ramBytes, epoch = bus.ramEpoch
                #expect(throws: SSDKernelPatch.Failure.self) {
                    try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: true, bus: &bus)
                }
                #expect(!patch.installed && bus.ramBytes == snapshot && bus.ramEpoch == epoch)
            }
        }
    }

    @Test func readinessAndMissingDevice() throws {
        try withBus(.cube, banks: [1, 0, 0, 0]) { bus in
            var patch = patch(donor: 0x2000, slot: 0x4000)
            try load(&bus, donor: 0x2000, slot: 0x4000)
            let epoch = bus.ramEpoch
            try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: false, bus: &bus)
            try patch.installIfReady(pc: NeXTBus.ramBase + 0x2000, supervisor: true, bus: &bus)
            #expect(!patch.installed && bus.ramEpoch == epoch)
            bus.pvBlock = nil
            #expect(throws: SSDKernelPatch.Failure.self) {
                try patch.installIfReady(pc: NeXTBus.ramBase + 0x1000, supervisor: true, bus: &bus)
            }
            #expect(!patch.installed && bus.ramEpoch == epoch)
        }
    }

    @Test func conflictingAliasWritesAreRejected() throws {
        var patch = SSDKernelPatch(ready: [0..<4], donor: 0..<8, original: Array(repeating: 0, count: 8),
                                   replacement: Array(1...8), strategySlot: 8, strategyAddress: 0,
                                   driverAddress: 100, ramBase: 0)
        var ram = Array(repeating: UInt8(0), count: 12)
        #expect(throws: SSDKernelPatch.Failure.self) {
            try patch.installIfReady(pc: 0, supervisor: true, ram: &ram, hasPV: true, ramIndex: { $0 % 4 })
        }
        #expect(!patch.installed && ram.allSatisfy { $0 == 0 })
    }
}
