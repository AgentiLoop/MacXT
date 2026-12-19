import EmulatorMedia
import Intel82077
import NeXTBoardFacts
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The floppy controller on the board: its addresses, its interrupt, and its transfers through
// the board's DMA channel. The controller itself is tested in MacXTChips (Intel82077Tests).

private func floppyROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

/// A disk image whose every sector starts with its number and is filled with a byte of it.
private func diskImage(bytes: Int = 1_474_560) -> Data {
    var image = Data(count: bytes)
    for sector in 0..<bytes / 512 {
        image.replaceSubrange(sector * 512..<sector * 512 + 512, with: [UInt8](repeating: UInt8(truncatingIfNeeded: sector &* 3 &+ 1), count: 512))
        image[sector * 512] = UInt8(sector >> 8)
        image[sector * 512 + 1] = UInt8(truncatingIfNeeded: sector)
    }
    return image
}

/// A board with a floppy drive, the controller set up as NeXT's kernels set it up.
private struct FloppyHost {
    var bus: NeXTBus
    let fdc: UInt32 = 0x0201_4100
    let buffer: UInt32 = 0x0400_1000

    init(_ board: MachineType = .cube, media: Media? = nil, drive: Bool = true) throws {
        bus = try NeXTBus(rom: floppyROM(), machine: board, floppyDrive: drive)
        if let media { try bus.insertFloppy(media) }
        try bus.writeLong(0x80, at: 0x0200_7800)             // only the floppy's interrupt
        try bus.writeByte(0x00, at: fdc + 2)
        try bus.writeByte(0x04, at: fdc + 2)
        try send([0x13, 0x00, 0x58, 0x00])                   // implied seeks, no polling
        try bus.writeByte(0x1C, at: fdc + 4)
        try bus.writeByte(0x00, at: fdc + 7)
        try send([0x03, 0xD2, 0x10])
        try bus.writeByte(0x14, at: fdc + 2)
    }
    mutating func send(_ bytes: [UInt8]) throws {
        for byte in bytes {
            #expect(try bus.readByte(at: fdc + 4) & 0xC0 == 0x80)
            try bus.writeByte(byte, at: fdc + 5)
        }
    }
    mutating func results(_ count: Int = 7) throws -> [UInt8] {
        try (0..<count).map { _ in
            #expect(try bus.readByte(at: fdc + 4) == 0xD0)
            return try bus.readByte(at: fdc + 5)
        }
    }
    /// The DMA channel as the kernel prepares it for the floppy, and the board's switch to it.
    mutating func channel(bytes: Int, toMemory: Bool) throws {
        try bus.writeLong(0x0010_0000, at: 0x0200_0010)
        if toMemory { try bus.writeLong(0x0014_0000, at: 0x0200_0010) }
        try bus.writeLong(buffer, at: 0x0200_4210)
        try bus.writeLong(buffer + UInt32(bytes), at: 0x0200_4014)
        try bus.writeLong(toMemory ? 0x0005_0000 : 0x0001_0000, at: 0x0200_0010)
        try bus.writeByte(try bus.readByte(at: fdc + 8) | 0x40, at: fdc + 8)
    }
    /// Runs the machine until the controller interrupts; the microseconds that took, to the
    /// next hundred.
    mutating func untilInterrupt(atMost limit: Int = 2_000_000) throws -> Int {
        let step = bus.instructions(forMicroseconds: 100)
        var waited = 0
        while try bus.longRead(at: 0x0200_7000) & 0x80 == 0 && waited < limit {
            try bus.advance(instructions: step)
            waited += 100
        }
        return waited
    }
    mutating func memory(_ count: Int, at offset: Int = 0) throws -> [UInt8] {
        try (0..<count).map { try bus.readByte(at: buffer + UInt32(offset + $0)) }
    }
}

@Test(arguments: MachineType.allCases)
func floppyRegistersAnswerAtTheirAddresses(board: MachineType) throws {
    var bus = try NeXTBus(rom: floppyROM(), machine: board, floppyDrive: true)
    let facts = board.facts
    #expect(try bus.readByte(at: 0x0201_4100) == 0x06)
    #expect(try bus.readByte(at: 0x0201_4101) == 0xC0)
    #expect(try bus.readByte(at: 0x0201_4104) == 0x00)
    #expect(try bus.readByte(at: 0x0201_4107) == 0x78)
    #expect(try bus.readByte(at: 0x0201_4108) == 0x00)
    // Registers 3 and 6 of the block are the board's, not the chip's.
    #expect(try bus.readByte(at: 0x0201_4103) == facts.floppyRegister3)
    #expect(try bus.readByte(at: 0x0201_4106) == facts.floppyRegister6)
    // The ROMs of the non-turbo boards reach device space at $021xxxxx too.
    try bus.writeByte(0x14, at: 0x0211_4102)
    #expect(try bus.readByte(at: 0x0201_4102) == 0x14 && bus.readByte(at: 0x0211_4101) == 0xC1)
    // Nine registers and no more.
    #expect(throws: MachineError.unmapped(0x0201_4109, write: false)) { try bus.readByte(at: 0x0201_4109) }
    #expect(throws: MachineError.unmapped(0x0201_4140, write: true)) { try bus.writeByte(0, at: 0x0201_4140) }
    try bus.insertFloppy(Media(data: Data(count: 737_280)))
    #expect(try bus.readByte(at: 0x0201_4108) == 0x03 && bus.floppyHasMedia == true)
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0201_4102) == 0x00 && bus.readByte(at: 0x0201_4108) == 0x03)
}

/// A board without a floppy drive: bit 2 of the board's register says so, and the kernel's
/// probe of the controller goes through without an interrupt.
@Test(arguments: MachineType.allCases)
func floppyControllerWithoutADrive(board: MachineType) throws {
    var host = try FloppyHost(board, drive: false)
    #expect(host.bus.floppyHasMedia == nil)
    #expect(try host.bus.readByte(at: host.fdc + 8) == 0x04)
    #expect(try host.bus.readByte(at: host.fdc) == 0x16)
    try host.send([0x12, 0x03])
    try host.bus.advance(instructions: NeXTBus.instructions(forMicroseconds: 50_000))
    #expect(try host.bus.longRead(at: 0x0200_7000) & 0x80 == 0 && host.bus.interruptLevel == 0)
    // Inserting a disk where there is no drive does nothing.
    try host.bus.insertFloppy(Media(data: Data(count: 1_474_560)))
    #expect(try host.bus.readByte(at: host.fdc + 8) == 0x04)
}

@Test func floppyPollingInterruptReachesTheProcessor() throws {
    var bus = try NeXTBus(rom: floppyROM(), machine: .cube, floppyDrive: true)
    try bus.writeLong(0x80, at: 0x0200_7800)
    try bus.writeByte(0x04, at: 0x0201_4102)
    try bus.advance(instructions: NeXTBus.instructions(forMicroseconds: Int(Floppy.pollDelay) - 100))
    #expect(try bus.longRead(at: 0x0200_7000) & 0x80 == 0)
    try bus.advance(instructions: NeXTBus.instructions(forMicroseconds: 200))
    #expect(try bus.longRead(at: 0x0200_7000) & 0x80 != 0 && bus.interruptLevel == 3)
    #expect(try bus.readByte(at: 0x0201_4100) & 0x80 != 0)
    try bus.writeByte(0x08, at: 0x0201_4105)        // SENSE INTERRUPT STATUS
    #expect(try bus.longRead(at: 0x0200_7000) & 0x80 == 0 && bus.interruptLevel == 0)
    #expect(try bus.readByte(at: 0x0201_4105) == 0xC0)
}

@Test(arguments: MachineType.allCases)
func floppyReadsSectorsIntoMemory(board: MachineType) throws {
    let image = diskImage()
    var host = try FloppyHost(board, media: Media(data: image))
    try host.channel(bytes: 3 * 512, toMemory: true)
    try host.send([0x46, 0x04, 0x02, 0x01, 0x04, 0x02, 0x06, 0x1B, 0xFF])   // cylinder 2, head 1, sectors 4-6
    let took = try host.untilInterrupt()
    let expected = 2 * 3_000 + 3 * 11_111
    #expect(took >= expected && took <= expected + 200)
    #expect(host.bus.interruptLevel == 3)
    #expect(try host.results() == [0x64, 0x80, 0x00, 0x02, 0x01, 0x07, 0x02])
    #expect(try host.bus.longRead(at: 0x0200_7000) & 0x80 == 0)
    let first = ((2 * 2 + 1) * 18 + 3) * 512
    #expect(try host.memory(3 * 512) == [UInt8](image[first..<first + 3 * 512]))
    #expect(try host.bus.longRead(at: 0x0200_4010) == host.buffer + 3 * 512)
    #expect(try host.bus.longRead(at: 0x0200_0010) & 0x0800_0000 != 0)       // the channel is complete
}

@Test func floppyReadInABatchMatchesSingleTicks() throws {
    let image = diskImage()
    var single = try FloppyHost(media: Media(data: image))
    try single.channel(bytes: 2 * 512, toMemory: true)
    try single.send([0x46, 0x00, 0x01, 0x00, 0x01, 0x02, 0x02, 0x1B, 0xFF])
    var batch = single
    let count = NeXTBus.instructions(forMicroseconds: 30_000)
    for _ in 0..<count { try single.bus.tick() }
    try batch.bus.advance(instructions: count)
    #expect(try batch.bus.longRead(at: 0x0200_7000) == single.bus.longRead(at: 0x0200_7000))
    #expect(try batch.results() == single.results())
    #expect(try batch.memory(1024) == single.memory(1024))
    #expect(try batch.memory(512) == [UInt8](image[18 * 2 * 512..<18 * 2 * 512 + 512]))
}

@Test(arguments: [MachineType.cube, .colorStationTurbo])
func floppyWritesAndFormatsItsImage(board: MachineType) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-fd-\(UUID().uuidString).img")
    #expect(FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x33, count: 1_474_560)))
    defer { try? FileManager.default.removeItem(at: url) }
    var host = try FloppyHost(board, media: Media(url: url, writable: true))
    #expect(try host.bus.readByte(at: host.fdc) == 0x06)        // not write protected
    // Two sectors from memory.
    for index in 0..<1024 { try host.bus.writeByte(UInt8(truncatingIfNeeded: index &* 11), at: host.buffer + UInt32(index)) }
    try host.channel(bytes: 1024, toMemory: false)
    try host.send([0x45, 0x00, 0x00, 0x00, 0x05, 0x02, 0x06, 0x1B, 0xFF])
    _ = try host.untilInterrupt()
    #expect(try host.results() == [0x60, 0x80, 0x00, 0x00, 0x00, 0x07, 0x02])
    // A track formatted: 18 addresses of four bytes, the fill byte $5A.
    for sector in 0..<18 {
        for (index, byte) in [1, 0, UInt8(sector + 1), 2].enumerated() {
            try host.bus.writeByte(byte, at: host.buffer + UInt32(sector * 4 + index))
        }
    }
    try host.send([0x0F, 0x00, 0x01])
    _ = try host.untilInterrupt()
    try host.send([0x08])
    #expect(try host.results(2) == [0x20, 0x01])
    try host.channel(bytes: 80, toMemory: false)
    try host.send([0x4D, 0x00, 0x02, 0x12, 0x65, 0x5A])
    let took = try host.untilInterrupt()
    #expect(took >= 199_900 && took <= 200_200)
    #expect(try host.results()[0] == 0x00)
    let file = try Data(contentsOf: url)
    #expect([UInt8](file[4 * 512..<6 * 512]) == (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 11) })
    #expect(file[3 * 512] == 0x33 && file[6 * 512] == 0x33)
    let track = 2 * 18 * 512
    #expect(file[track..<track + 18 * 512].allSatisfy { $0 == 0x5A })
    #expect(file[track - 1] == 0x33 && file[track + 18 * 512] == 0x33)
    // The kernel's eject: bit 7 of the board's register.
    try host.bus.writeByte(0xC0, at: host.fdc + 8)
    #expect(host.bus.floppyHasMedia == false)
    #expect(try host.bus.readByte(at: host.fdc + 8) == 0)
}

@Test func floppyCommandNoGuestGivesStopsTheMachine() throws {
    var host = try FloppyHost()
    #expect(throws: Floppy.Unsupported.command(0x10)) { try host.bus.writeByte(0x10, at: host.fdc + 5) }
}

@Test func machineChangesTheDiskInItsFloppyDrive() throws {
    let machine = try NeXTMachine(rom: floppyROM(), model: .m68040, floppyDrive: true)
    #expect(machine.hasMedia(in: .floppy) == false && machine.hasMedia(in: .cdROM) == nil)
    try machine.insert(Media(data: Data(count: 2_949_120)), in: .floppy)
    #expect(machine.hasMedia(in: .floppy) == true)
    #expect(throws: Floppy.ImageError.self) { try machine.insert(Media(data: Data(count: 512)), in: .floppy) }
    // The disk stays in the drive over a reset.
    try machine.reset()
    #expect(machine.hasMedia(in: .floppy) == true)
    try machine.insert(nil, in: .floppy)
    #expect(machine.hasMedia(in: .floppy) == false)
    #expect(try NeXTMachine(rom: floppyROM(), model: .m68040).hasMedia(in: .floppy) == nil)
}
