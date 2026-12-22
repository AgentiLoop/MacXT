import Testing
import NeXTTurboMemoryController

private func long(_ tmc: TMC, _ offset: UInt32) -> UInt32 {
    (0..<4).reduce(0) { $0 << 8 | UInt32(tmc.readByte(offset + $1)) }
}

@Test func tmcIdentityForEachTurboBoard() {
    #expect(TMC(station: false, color: false).systemControl1 == 0x8017)
    #expect(TMC(station: true, color: false).systemControl1 == 0x4017)
    #expect(TMC(station: true, color: true).systemControl1 == 0x5017)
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
    #expect(long(tmc, 16) == 0)
    tmc.writeByte(0xFF, offset: 18, interrupts: &interrupts)
    #expect(tmc.readByte(18) == 0xFB) // no parity memory
    tmc.writeByte(1, offset: 35, interrupts: &interrupts)
    #expect(interrupts == TMC.nmiIRQ)
    tmc.writeByte(0, offset: 35, interrupts: &interrupts)
    #expect(interrupts == 0)
    tmc.videoRetrace(interrupts: &interrupts)
    #expect(interrupts == 0) // not enabled
    tmc.writeByte(2, offset: 128, interrupts: &interrupts)
    tmc.videoRetrace(interrupts: &interrupts)
    #expect(interrupts == TMC.videoIRQ)
    #expect(tmc.readByte(128) == 3)
    tmc.writeByte(3, offset: 128, interrupts: &interrupts) // writing bit 0 clears it
    #expect(interrupts == 0)
    #expect(tmc.readByte(128) == 2)
    #expect(tmc.readByte(200) == 0)
}

// The parity bit never holds (the ROM's sizing finds no parity SIMMs); only a 1 in bit 0 of
// the video register takes a standing retrace interrupt back (CLEANROOM_SPEC.md 3.6).
@Test func tmcControlLanesAndVideoAcknowledgement() {
    var tmc = TMC(station: false, color: false)
    var interrupts: UInt32 = 0x4000_0008
    for lane: UInt32 in 16...19 {
        for value in UInt16(0)...255 {
            tmc.writeByte(UInt8(value), offset: lane, interrupts: &interrupts)
            let expected = lane == 18 ? UInt8(value) & 0xFB : UInt8(value)
            #expect(tmc.readByte(lane) == expected)
            #expect(interrupts == 0x4000_0008)
        }
    }
    #expect(long(tmc, 16) == 0xFFFF_FBFF)
    for value in UInt16(0)...255 {
        tmc.writeByte(2, offset: 128, interrupts: &interrupts)
        tmc.videoRetrace(interrupts: &interrupts)
        #expect(tmc.readByte(128) == 3)
        tmc.writeByte(UInt8(value), offset: 128, interrupts: &interrupts)
        let standing: UInt8 = value & 1 == 0 ? 1 : 0
        #expect(tmc.readByte(128) == UInt8(value) & 0xFE | standing)
        #expect(interrupts == (0x4000_0008 | (value & 1 == 0 ? TMC.videoIRQ : 0)))
        tmc.videoRetrace(interrupts: &interrupts)
        #expect(tmc.readByte(128) == (UInt8(value) & 0xFE | (value & 2 == 0 ? standing : 1)))
        let beforeReset = interrupts
        tmc.reset()
        #expect(tmc.readByte(128) == 0 && long(tmc, 16) == 0)
        #expect(interrupts == beforeReset)
        interrupts = 0x4000_0008
    }
}
