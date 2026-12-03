import Foundation
import Testing
@testable import MacXT

private func dspROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

// Previous src/dsp/dsp.c 920–1060 with DSP_TYPE_NONE: fixed readback, writes ignored.
@Test(arguments: CPUModel.allCases) func dspHostPortWithoutDSP(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    for base: UInt32 in [0x0200_8000, 0x0200_8008, 0x0200_9FF8] {
        #expect(try bus.readLong(at: base) == 0x7FFF_FFFF)
        #expect(try bus.readLong(at: base + 4) == 0)
        for lane in UInt32(0)..<8 { try bus.writeByte(0xA5, at: base + lane) }
        #expect(try bus.readLong(at: base) == 0x7FFF_FFFF)
        #expect(try bus.readLong(at: base + 4) == 0)
    }
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_A000) }
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_7FFF) }
}

@Test func dspHostPortMirroredOn68040() throws {
    var bus = try NeXTBus(rom: dspROM(), model: .m68040)
    try bus.writeByte(0x08, at: 0x0210_8000) // the kernel's first host-port write
    #expect(try bus.readByte(at: 0x0210_8002) == 0xFF)
}

// Previous sysReg.c 364–395 and 475–505: the DSP control bits change only DSP state.
@Test(arguments: CPUModel.allCases) func scr2DSPBitsLatchWithoutSideEffects(model: CPUModel) throws {
    var bus = try NeXTBus(rom: dspROM(), model: model)
    try bus.writeLong(.max, at: 0x0200_7800)
    for (lane, value): (UInt32, UInt8) in [(0, 0x80), (0, 0xF8), (0, 0x18), (3, 0x20), (3, 0x60), (3, 0xE0), (3, 0)] {
        try bus.writeByte(value, at: 0x0200_D000 + lane)
        #expect(try bus.readByte(at: 0x0200_D000 + lane) == value)
        #expect(try bus.readLong(at: 0x0200_7000) == 0)
        #expect(bus.interruptLevel == 0)
    }
    try bus.writeByte(0x83, at: 0x0200_D000) // DSP start alongside both software interrupts
    #expect(try bus.readLong(at: 0x0200_7000) == 3)
    try bus.writeLong(0x00FF_08A0, at: 0x0200_D000) // the NeXTSTEP 3.3 kernel's write
    #expect(try bus.readLong(at: 0x0200_D000) & 0xFFFF_00FF == 0x00FF_00A0)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    bus.resetDevices()
    #expect(try bus.readLong(at: 0x0200_D000) == 0)
}
