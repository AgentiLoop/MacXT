import NeXTDMA
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The twelve DMA channels at the addresses NetBSD's next68k/include/nextdmareg.h gives.
private func dmaROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test(arguments: CPUModel.allCases) func dmaChannelPointerStorage(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dmaROM(), model: model)
    // Every channel's next/limit/start/stop, saved set where present, and init. The
    // channels that have a saved set come first.
    let saved: [UInt32] = [0x010, 0x040, 0x080, 0x110, 0x150]
    let bases = saved + [0x050, 0x090, 0x0C0, 0x0D0, 0x180, 0x1C0, 0x1D0]
    for (index, base) in bases.enumerated() {
        for register in UInt32(0)..<4 {
            let value = UInt32(index) << 16 | register
            try bus.writeLong(value, at: 0x0200_4000 + base + register * 4)
            if saved.contains(base) { try bus.writeLong(~value, at: 0x0200_3FF0 + base + register * 4) }
        }
    }
    for (index, base) in bases.enumerated() {
        for register in UInt32(0)..<4 {
            let value = UInt32(index) << 16 | register
            #expect(try bus.longRead(at: 0x0200_4000 + base + register * 4) == value)
            if saved.contains(base) { #expect(try bus.longRead(at: 0x0200_3FF0 + base + register * 4) == ~value) }
        }
        #expect(try bus.longRead(at: 0x0200_0000 + base) == 0)
    }
    // The init register writes and reads next; bit 12 of the address is ignored.
    try bus.writeLong(0x0400_1238, at: 0x0200_4310)
    #expect(try bus.longRead(at: 0x0200_4110) == 0x0400_1238)
    #expect(try bus.longRead(at: 0x0200_5110) == 0x0400_1238)
    #expect(try bus.longRead(at: 0x0200_1110) == 0)
    // 32-bit only; unassigned offsets stay unmapped.
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_4108) }
    #expect(throws: MachineError.self) { try bus.writeWord(0, at: 0x0200_4108) }
    for address: UInt32 in [0x0200_4060, 0x0200_43C4, 0x0200_0020, 0x0200_4380] {
        #expect(throws: MachineError.self) { try bus.longRead(at: address) }
    }
}

@Test func dmaEthernetSavedStartOn68040Mirror() throws {
    var bus = try NeXTBus(rom: dmaROM(), model: .m68040)
    #expect(try bus.longRead(at: 0x0210_4108) == 0)
    try bus.writeLong(0x0400_0000, at: 0x0210_4108)
    #expect(try bus.longRead(at: 0x0200_4108) == 0x0400_0000)
}

@Test func dmaCSRCommandsAndInterruptRelease() throws {
    var bus = try NeXTBus(rom: dmaROM())
    let csr: UInt32 = 0x0200_0010 // SCSI
    try bus.writeLong(0x0003_0000, at: csr) // set enable + single update
    #expect(try bus.longRead(at: csr) == 0x0300_0000)
    try bus.writeLong(0x0010_0000, at: csr) // reset
    #expect(try bus.longRead(at: csr) == 0)
    // A CSR write without COMPLETE releases the channel's interrupt.
    try bus.writeLong(0x0400_0000, at: 0x0200_7000)
    try bus.writeLong(0x0004_0000, at: csr) // direction only
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeLong(0x0001_0000, at: csr)
    bus.resetDevices()
    #expect(try bus.longRead(at: csr) == 0)
}

@Test func dmaMemoryToMemoryIsUnsupported() throws {
    var bus = try NeXTBus(rom: dmaROM())
    // R2M with next == limit cannot enable; M2R alone is accepted.
    try bus.writeLong(0x0001_0000, at: 0x0200_01C0)
    #expect(try bus.longRead(at: 0x0200_01C0) == 0)
    try bus.writeLong(0x0400_0000, at: 0x0200_41D0)
    try bus.writeLong(0x0400_0010, at: 0x0200_41D4)
    try bus.writeLong(0x0001_0000, at: 0x0200_01D0)
    try bus.writeLong(0x0400_0100, at: 0x0200_41C0)
    try bus.writeLong(0x0400_0110, at: 0x0200_41C4)
    #expect(throws: DMAController.Unsupported.self) { try bus.writeLong(0x0001_0000, at: 0x0200_01C0) }
}
