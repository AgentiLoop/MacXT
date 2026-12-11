import NeXTOpticalController
import OpticalECC
import Foundation
import Testing
@testable import MacXT

private func opticalROM(_ program: [UInt8] = [0x4E, 0x70]) -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<(0x100 + program.count), with: program)
    return Data(rom)
}

@Test func opticalAddressLanesAndSectorMask() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x1234_AB00, at: 0x0201_2000)
    #expect(try bus.readLong(at: 0x0201_2000) == 0x1234_0B00)
    try bus.writeWord(0x5678, at: 0x0201_2000)
    #expect(try bus.readWord(at: 0x0201_2000) == 0x5678)
    for value in UInt16(0)...255 {
        try bus.writeByte(UInt8(value), at: 0x0201_2002)
        try bus.writeByte(UInt8(value), at: 0x0201_2003)
        try bus.writeByte(UInt8(value), at: 0x0201_2005)
        #expect(try bus.readByte(at: 0x0201_2002) == UInt8(value & 15))
        #expect(try bus.readByte(at: 0x0201_2003) == UInt8(value))
        #expect(try bus.readByte(at: 0x0201_2005) == UInt8(value))
        #expect(try bus.readByte(at: 0x0201_2004) == 0)
        #expect(bus.interruptLevel == 0)
    }
}

@Test func opticalResetStatusAndInterruptRelease() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x1234_ABCD, at: 0x0201_2000)
    try bus.writeByte(0xFF, at: 0x0201_2005)
    try bus.writeLong(0x2000, at: 0x0200_7800)
    for value in UInt16(0)...255 where value & 2 == 0 {
        // Inject a stale disk bit through the existing writable board status register.
        try bus.writeLong(0x2001, at: 0x0200_7000)
        #expect(bus.interruptLevel == 3)
        try bus.writeByte(UInt8(value), at: 0x0201_2004)
        #expect(try bus.readLong(at: 0x0200_7000) == 1)
        #expect(bus.interruptLevel == 0)
        #expect(try bus.readWord(at: 0x0201_2004) == 0x00FF)
        #expect(try bus.readLong(at: 0x0201_2000) == 0x1234_0BCD)
    }
    try bus.writeLong(0x2001, at: 0x0200_7000)
    try bus.writeByte(0xFF, at: 0x0201_2005)
    #expect(try bus.readLong(at: 0x0200_7000) == 1)
    #expect(bus.interruptLevel == 0)
}

@Test func opticalUnsupportedControlsAndBounds() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x2001, at: 0x0200_7000)
    for value in UInt16(0)...255 where value & 2 != 0 {
        #expect(throws: OpticalController.Unsupported.floppySelect) {
            try bus.writeByte(UInt8(value), at: 0x0201_2004)
        }
        #expect(try bus.readLong(at: 0x0200_7000) == 0x2001)
    }
    for address: UInt32 in [0x0201_1FFF, 0x0201_2017, 0x0201_201F, 0x0201_4000 - 9] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
}

@Test(arguments: CPUModel.allCases) func opticalGuestStartup(model: CPUModel) throws {
    // MOVE.L #$1234ABCD,address; MOVE.B #1,status; CLR.B status;
    // MOVE.B #$FF,mask; MOVE.L address,D0; STOP #$2700.
    let program: [UInt8] = [0x23, 0xFC, 0x12, 0x34, 0xAB, 0xCD, 2, 1, 0x20, 0,
                           0x13, 0xFC, 0, 1, 2, 1, 0x20, 4,
                           0x42, 0x39, 2, 1, 0x20, 4,
                           0x13, 0xFC, 0, 0xFF, 2, 1, 0x20, 5,
                           0x20, 0x39, 2, 1, 0x20, 0,
                           0x23, 0xC0, 4, 0, 0, 0,
                           0x4E, 0x72, 0x27, 0]
    let machine = try NeXTMachine(rom: opticalROM(program), model: model)
    try machine.run(instructions: 10)
    #expect(machine.instructions == 7)
    #expect(machine.cpu.isStopped)
    #expect(try machine.bus.readLong(at: NeXTBus.ramBase) == 0x1234_0BCD)
    #expect(try machine.bus.readWord(at: 0x0201_2004) == 0x00FF)
    #expect(machine.bus.interruptLevel == 0)
}

@Test(arguments: CPUModel.allCases) func opticalHostAndGuestReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: opticalROM(), model: model)
    for hostReset in [false, true] {
        try machine.bus.writeLong(0x1234_ABCD, at: 0x0201_2000)
        try machine.bus.writeByte(0xFF, at: 0x0201_2005)
        try machine.bus.writeByte(0x55, at: NeXTBus.ramBase)
        try machine.bus.writeByte(0xAA, at: NeXTBus.videoBase)
        if hostReset { try machine.reset() } else { try machine.run(instructions: 1) }
        #expect(try machine.bus.readLong(at: 0x0201_2000) == 0)
        #expect(try machine.bus.readWord(at: 0x0201_2004) == 0)
        #expect(try machine.bus.readByte(at: NeXTBus.ramBase) == 0x55)
        #expect(try machine.bus.readByte(at: NeXTBus.videoBase) == 0xAA)
    }
}

// The optical storage processor with no drive connected.
@Test func opticalFormatterAndFlagRegisters() throws {
    var bus = try NeXTBus(rom: opticalROM(), model: .m68040)
    // The write the Rev 2.5 v66 ROM makes at $010038AC, through the $02100000 mirror.
    try bus.writeByte(0x5A, at: 0x0211_2010)
    #expect(try bus.readByte(at: 0x0201_2010) == 0x5A)
    for offset: UInt32 in 0x10...0x16 {
        try bus.writeByte(UInt8(offset), at: 0x0201_2000 + offset)
        #expect(try bus.readByte(at: 0x0201_2020 + offset) == UInt8(offset)) // repeats every $20
    }
    try bus.writeByte(0x12, at: 0x0201_2008)                 // drive command high
    try bus.writeByte(0x34, at: 0x0201_2009)                 // drive command low: no drive
    #expect(try bus.readWord(at: 0x0201_2008) == 0x1234)
    try bus.writeByte(0x20, at: 0x0201_2007)                 // formatter Read Status
    #expect(try bus.readWord(at: 0x0201_2008) == 0)
    try bus.writeByte(0xFF, at: 0x0201_200A)                 // error status/ECC count are read-only
    #expect(try bus.readWord(at: 0x0201_200A) == 0)
    try bus.writeByte(0x31, at: 0x0201_200C)
    #expect(try bus.readByte(at: 0x0201_200C) == 0x31)
    try bus.writeByte(0x01, at: 0x0201_2006)                 // select drive 1: nothing attached
    #expect(try bus.readByte(at: 0x0201_2004) == 0)
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0201_2010) == 0)
}

// t_rem[1] is the generator's remainder coefficients.
@Test func reedSolomonEncodesAndCorrects() {
    var codeword = [UInt8](repeating: 0, count: 36)
    codeword[31] = 1
    ReedSolomon.encode(&codeword, offset: 0, step: 1)
    #expect(Array(codeword[32..<36]) == [0x0F, 0x36, 0x78, 0x40])
    var sector = (0..<1296).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
    let data = Array(sector[0..<1024])
    ReedSolomon.encodeSector(&sector)
    var damaged = sector
    damaged[5] ^= 0x55; damaged[40] ^= 0x01; damaged[700] ^= 0xFF; damaged[701] ^= 0x10
    #expect(ReedSolomon.decodeSector(&damaged) == 4)
    #expect(Array(damaged[0..<1024]) == data)
    var clean = sector
    #expect(ReedSolomon.decodeSector(&clean) == 0)
}

// The Rev 2.5 v66 ROM's ECC self-test sequence ($010038AC–$01003990), with ECC disabled.
@Test func opticalECCRoundTripThroughDMA() throws {
    var bus = try NeXTBus(rom: opticalROM(), model: .m68040)
    let source: UInt32 = 0x0400_1000, target: UInt32 = 0x0400_2000
    for index in 0..<1024 { try bus.writeByte(UInt8(truncatingIfNeeded: index * 5), at: source + UInt32(index)) }
    try bus.writeByte(0xFC, at: 0x0201_2004)
    try bus.writeByte(0x40, at: 0x0201_2006)                 // ECC disabled
    try bus.writeLong(0x0030_0000, at: 0x0200_0050)          // DMA reset + initialize buffers
    try bus.writeLong(source, at: 0x0200_4050)
    try bus.writeLong(source + 0x400, at: 0x0200_4054)
    try bus.writeByte(0x40, at: 0x0201_2007)                 // ECC write: memory to buffer
    try bus.writeLong(0x0001_0000, at: 0x0200_0050)
    for _ in 0..<10_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0201_2004) & 0x08 != 0)  // ECC done
    try bus.writeLong(0x0034_0000, at: 0x0200_0050)          // reset, init buffers, device to memory
    try bus.writeLong(target, at: 0x0200_4050)
    try bus.writeLong(target + 0x510, at: 0x0200_4054)
    try bus.writeLong(0x0005_0000, at: 0x0200_0050)
    try bus.writeByte(0xFC, at: 0x0201_2004)
    try bus.writeByte(0x80, at: 0x0201_2007)                 // ECC read: encode and drain
    for _ in 0..<10_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0201_2004) & 0x08 != 0)
    var expected = (0..<1024).map { UInt8(truncatingIfNeeded: $0 * 5) } + [UInt8](repeating: 0, count: 272)
    ReedSolomon.encodeSector(&expected)
    for index in 0..<1296 { #expect(try bus.readByte(at: target + UInt32(index)) == expected[index]) }
    #expect(try bus.readLong(at: 0x0200_0050) & 0x0800_0000 != 0) // DMA complete
}
