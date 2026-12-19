import Foundation
import Testing
import NeXTBoardFacts
import NeXTcube
import NeXTstation
@testable import MacXTMachine

/// The machine takes what differs between the boards from the boards' own modules. These
/// tests hold the machine to them: every fact has to be what the guest then finds.

private func testROM() -> Data { Data(repeating: 0, count: 128 * 1024) }

@Test(arguments: MachineType.allCases)
func machineTypeNamesTheBoardItsModuleDescribes(type: MachineType) {
    let facts = type.facts
    #expect(facts.boardName == type.rawValue)
    #expect(facts.color == type.isColor && facts.turbo == type.isTurbo)
    #expect(facts == (type.isColor ? StationBoard.facts(turbo: type.isTurbo) : CubeBoard.facts(turbo: type.isTurbo)))
    #expect(MachineType(color: facts.color, turbo: facts.turbo) == type)
}

@Test(arguments: MachineType.allCases)
func busIsBuiltFromTheBoardsFacts(type: MachineType) throws {
    let facts = type.facts
    var bus = try NeXTBus(rom: testROM(), machine: type)
    #expect(bus.facts == facts && bus.color == facts.color && bus.turbo == facts.turbo)
    #expect(bus.ram.count == facts.mainMemoryBytes && bus.video.count == facts.videoMemoryBytes)
    #expect(bus.rowPixels == facts.standardRowPixels)
    // Video memory answers at the board's address and nowhere below it.
    try bus.writeLong(0x1234_5678, at: facts.videoAddress + 8)
    #expect(bus.video[8..<12].elementsEqual([0x12, 0x34, 0x56, 0x78]))
    #expect(try bus.longRead(at: facts.videoAddress + 8) == 0x1234_5678)
    // A window longer than the memory shows it again.
    let behind = facts.videoAddress + UInt32(facts.videoMemoryBytes) + 8
    if facts.videoWindowBytes != nil {
        #expect(try bus.longRead(at: behind) == 0x1234_5678)
    } else {
        #expect(throws: (any Error).self) { try bus.longRead(at: behind) }
    }
    // System control 1, and the slot ID register beside it: slot 0 on every board.
    #expect(try bus.longRead(at: 0x0200_C000) == facts.systemControl1)
    #expect(try bus.longRead(at: 0x0200_C800) == 0)
    // System control 2 as a reset leaves it.
    #expect(try bus.longRead(at: 0x0200_D000) == facts.scr2Reset)
    // The interrupt mask reads back what was written.
    try bus.writeLong(0, at: 0x0200_7800)
    #expect(try bus.longRead(at: 0x0200_7800) == 0)
    try bus.writeLong(.max, at: 0x0200_7800)
    #expect(try bus.longRead(at: 0x0200_7800) == .max)
    // Offsets 3 and 6 of the floppy block are no registers of the controller: no guest reads
    // them, and they read 0 with and without a drive.
    #expect(try bus.readByte(at: 0x0201_4103) == 0 && bus.readByte(at: 0x0201_4106) == 0)
    var withDrive = try NeXTBus(rom: testROM(), machine: type, floppyDrive: true)
    #expect(try withDrive.readByte(at: 0x0201_4103) == 0 && withDrive.readByte(at: 0x0201_4106) == 0)
}

@Test(arguments: MachineType.allCases)
func nextBusAnswersOnlyWhereTheBoardHasIt(type: MachineType) throws {
    let facts = type.facts
    var bus = try NeXTBus(rom: testROM(), machine: type)
    // The interface chip's control register in board space.
    if facts.chipInBoardSpace {
        try bus.writeLong(0xA5A5_5A5A, at: 0x0202_0000)
        #expect(try bus.longRead(at: 0x0202_0000) == 0xA5A5_5A5A)
    } else {
        #expect(throws: NeXTBusError(address: 0x0202_0000, write: false)) { try bus.readByte(at: 0x0202_0000) }
        #expect(throws: NeXTBusError(address: 0x0202_0000, write: true)) { try bus.writeByte(0, at: 0x0202_0000) }
    }
    // The slot registers at the top of slot 0.
    if facts.hasNextBusSlots {
        try bus.writeByte(0x80, at: 0xF0FF_FFEC)
        #expect(try bus.readByte(at: 0xF0FF_FFEC) == 0x80)
    } else {
        #expect(throws: NeXTBusError(address: 0xF0FF_FFEC, write: false)) { try bus.readByte(at: 0xF0FF_FFEC) }
    }
    // A NeXTdimension needs a slot.
    if facts.hasNextBusSlots {
        #expect(try NeXTBus(rom: testROM(), machine: type, dimensionROM: testROM()).dimension != nil)
    } else {
        #expect(throws: MachineError.needsCube) { _ = try NeXTBus(rom: testROM(), machine: type, dimensionROM: testROM()) }
    }
}

@Test(arguments: MachineType.allCases)
func memoryWriteFunctionsOnlyWhereTheBoardBlends(type: MachineType) throws {
    let facts = type.facts
    var bus = try NeXTBus(rom: testROM(), machine: type)
    bus.ram[0x100] = 0b0110_1100
    // Function 1 (add, saturating) through the alias of main memory at $14000000.
    if facts.blendsWrites {
        try bus.writeByte(0b0101_0101, at: 0x1400_0100)
        #expect(bus.ram[0x100] == 0b1011_1101)
    } else {
        #expect(throws: (any Error).self) { try bus.writeByte(0b0101_0101, at: 0x1400_0100) }
        #expect(bus.ram[0x100] == 0b0110_1100)
    }
}

@Test func colourRegistersAnswerOnlyOnTheStations() throws {
    for type in MachineType.allCases {
        var bus = try NeXTBus(rom: testROM(), machine: type)
        let dac: UInt32 = type.isTurbo ? 0x0201_C000 : 0x0201_8100
        if type.isColor {
            try bus.writeByte(0x05, at: dac)          // the Bt463's address, low byte
            #expect(try bus.readByte(at: dac) == 0x05)
        } else {
            #expect(throws: (any Error).self) { try bus.readByte(at: dac) }
        }
    }
    // The video command byte of the non-turbo colour board.
    var color = try NeXTBus(rom: testROM(), machine: .colorStation)
    try color.writeByte(0x02, at: 0x0201_8180)
    #expect(try color.readByte(at: 0x0201_8180) == 0x02)
}

@Test func pictureConversionsAreTheBoards() {
    for (color, turbo) in [(false, false), (false, true), (true, false), (true, true)] {
        let pitch = BusMemory.rowPixels(color: color, turbo: turbo, screen: .standard)
        let bytes = BusMemory.pictureBytes(color: color, turbo: turbo, screen: .standard)
        let video = (0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }
        let viaMachine = BusMemory.rgba(video: video, color: color, turbo: turbo)
        if color {
            #expect(bytes == StationBoard.pictureBytes(rowPixels: pitch, width: 1120, height: 832))
            #expect(viaMachine == StationBoard.rgba(video: video, rowPixels: pitch, width: 1120, height: 832))
        } else {
            #expect(bytes == CubeBoard.pictureBytes(rowPixels: pitch, width: 1120, height: 832))
            #expect(viaMachine == CubeBoard.rgba(video: video, rowPixels: pitch, width: 1120, height: 832))
        }
    }
}
