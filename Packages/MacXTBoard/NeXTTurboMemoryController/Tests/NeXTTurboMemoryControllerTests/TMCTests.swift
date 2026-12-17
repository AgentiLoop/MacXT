import Testing
import NeXTTurboMemoryController

private func long(_ tmc: TMC, _ offset: UInt32) -> UInt32 {
    (0..<4).reduce(0) { $0 << 8 | UInt32(tmc.readByte(offset + $1)) }
}

@Test func tmcIdentityForEachTurboBoard() {
    #expect(TMC(station: false, color: false).systemControl1 == 0x0FFF_8FDF)
    #expect(TMC(station: true, color: false).systemControl1 == 0xFFFF_4FDF)
    #expect(TMC(station: true, color: true).systemControl1 == 0xFFFF_5FDF)
    #expect(TMC.register(0x0220_0010) == 0x10)
    #expect(TMC.register(0x0220_8000) == nil) // ADB
    #expect(TMC.register(0x0221_0000) == nil)
}

@Test func tmcDisplayCountsFollowTheChosenSizeWhateverIsWritten() {
    var tmc = TMC(station: false, color: false), interrupts: UInt32 = 0
    #expect(long(tmc, 136) & 0xFFF == 1120 / 4)
    #expect(long(tmc, 140) & 0xFFF == 832)
    tmc.displaySize = (1920, 1080)
    #expect(long(tmc, 136) & 0xFFF == 1920 / 4)
    #expect(long(tmc, 140) & 0xFFF == 1080)
    tmc.writeByte(0, offset: 143, interrupts: &interrupts)
    #expect(long(tmc, 140) & 0xFFF == 1080)
    tmc.reset()
    #expect(long(tmc, 140) & 0xFFF == 1080) // the size survives reset
}

@Test func tmcControlNMIAndRetraceInterrupt() {
    var tmc = TMC(station: true, color: true), interrupts: UInt32 = 0
    #expect(long(tmc, 16) == 0x0D17_038F)
    tmc.writeByte(0xFF, offset: 18, interrupts: &interrupts)
    #expect(tmc.readByte(18) == 0xFB) // no parity memory
    tmc.writeByte(1, offset: 35, interrupts: &interrupts)
    #expect(interrupts == TMC.nmiInterrupt)
    tmc.writeByte(0, offset: 35, interrupts: &interrupts)
    #expect(interrupts == 0)
    tmc.videoRetrace(interrupts: &interrupts)
    #expect(interrupts == 0) // not enabled
    tmc.writeByte(2, offset: 128, interrupts: &interrupts)
    tmc.videoRetrace(interrupts: &interrupts)
    #expect(interrupts == TMC.videoInterrupt)
    #expect(tmc.readByte(128) == 3)
    tmc.writeByte(3, offset: 128, interrupts: &interrupts) // writing bit 0 clears it
    #expect(interrupts == 0)
    #expect(tmc.readByte(128) == 2)
    #expect(tmc.readByte(200) == 0)
}
