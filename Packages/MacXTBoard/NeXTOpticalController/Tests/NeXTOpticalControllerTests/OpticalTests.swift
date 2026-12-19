import Testing
import NeXTOpticalController

/// Memory side of the optical DMA channel: hands out `source` while `open`, and collects what
/// it is given, `room` bytes at most.
private struct FakeDMA: OpticalDMA {
    var source: [UInt8] = []
    var open = true
    var room = Int.max
    var collected: [UInt8] = []

    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8] {
        guard open else { return [] }
        let bytes = Array(source.prefix(count))
        source.removeFirst(bytes.count)
        return bytes
    }

    mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        guard open else { return 0 }
        let taken = bytes.prefix(room)
        room -= taken.count
        collected += taken
        return taken.count
    }
}

/// What the NeXTcube's ROM does to the block with its check bytes (Rev 2.5 v66 at $010039AC).
private func romDamage(_ block: inout [UInt8]) {
    block[1] = ~block[1]
    block[50] &+= 1
    block[100] = ~block[100] &- 100
    block[200] &-= 1
    block[777] = ~block[777]
    block[890] &+= 23
    block[1111] = block[1110] &+ 39
    block[1290] &+= 22
    for index in 533..<565 {
        let remainder = Int32(bitPattern: ~UInt32(block[index])) % 47
        block[index] = UInt8(truncatingIfNeeded: remainder + 37)
    }
}

@Test func opticalRegistersAreTwentyThreeBytesAtTheirAddress() {
    #expect(OpticalController.register(0x0201_2000) == 0)
    #expect(OpticalController.register(0x0201_2016) == 22)
    #expect(OpticalController.register(0x0201_2017) == nil)
    #expect(OpticalController.register(0x0201_2020) == nil)
    #expect(OpticalController.register(0x0201_1FFF) == nil)
}

@Test func opticalRegistersGiveBackWhatWasWritten() {
    var chip = OpticalController()
    // What the kernel and the turbo ROM write with no drive attached.
    for (register, value): (Int, UInt8) in [(0, 0x88), (5, 0xF2), (6, 0x81), (12, 0xD0), (13, 0x36), (14, 1), (16, 5), (22, 3)] {
        chip.writeByte(value, register: register)
        #expect(chip.readByte(register) == value)
    }
    // The status stays 0: the kernel finds no drive.
    chip.writeByte(0x01, register: 4)
    chip.writeByte(0xFC, register: 4)
    #expect(chip.readByte(4) == 0)
    #expect(!chip.wantsService)
    chip.reset()
    #expect(chip.readByte(6) == 0)
}

/// The four commands of the ROM's power-on test, with the values it writes: NeXT's codes 81-86.
@Test func opticalPassesTheROMsBlockTest() {
    var chip = OpticalController(), dma = FakeDMA(), interrupts: UInt32 = 0
    var ram: [UInt8] = []
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0) }
    func run(_ chip: inout OpticalController, _ dma: inout FakeDMA) {
        #expect(chip.wantsService)
        chip.service(dma: &dma, ram: &ram, interrupts: &interrupts)
    }

    // 81: the block goes to the store. The ROM gives the command before it opens the channel.
    chip.writeByte(0x00, register: 6)
    chip.writeByte(0xFC, register: 4)
    chip.writeByte(0x00, register: 5)
    chip.writeByte(0x40, register: 6)
    dma.source = plain
    dma.open = false
    chip.writeByte(0x40, register: 7)
    run(&chip, &dma)
    #expect(chip.readByte(4) & 0x08 == 0 && !chip.wantsService)
    dma.open = true
    chip.channelChanged()
    run(&chip, &dma)
    #expect(chip.readByte(4) & 0x08 != 0)

    // 82: it comes back with its check bytes, 1296 bytes.
    chip.writeByte(0xFC, register: 4)
    #expect(chip.readByte(4) == 0)
    chip.writeByte(0x80, register: 7)
    run(&chip, &dma)
    #expect(chip.readByte(4) & 0x08 != 0)
    #expect(dma.collected.count == 1296)

    // 83, 84: damaged, it goes back to be put right; the count has to be 36.
    var damaged = dma.collected
    romDamage(&damaged)
    dma.source = damaged
    dma.collected = []
    chip.writeByte(0xFC, register: 4)
    chip.writeByte(0x60, register: 6)
    chip.writeByte(0x40, register: 7)
    run(&chip, &dma)
    #expect(chip.readByte(4) & 0x08 != 0)
    #expect(chip.readByte(11) == 36)

    // 85, 86: and comes back as it first was, 1024 bytes.
    chip.writeByte(0xFC, register: 4)
    chip.writeByte(0x80, register: 7)
    run(&chip, &dma)
    #expect(chip.readByte(4) & 0x08 != 0)
    #expect(dma.collected == plain)
    #expect(interrupts == 0)
}

@Test func opticalBlockMovesInAsManyPiecesAsTheChannelGives() {
    var chip = OpticalController(), dma = FakeDMA(), interrupts: UInt32 = 0
    var ram: [UInt8] = []
    let plain = (0..<1024).map { UInt8(truncatingIfNeeded: $0 &* 3) }
    chip.writeByte(0x40, register: 6)
    dma.source = Array(plain[..<1000])
    chip.writeByte(0x40, register: 7)
    chip.service(dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(4) == 0 && !chip.wantsService)
    dma.source = Array(plain[1000...])
    chip.channelChanged()
    chip.service(dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(4) == 0x08)

    chip.writeByte(0x60, register: 6)
    dma.room = 24
    chip.writeByte(0x80, register: 7)
    chip.service(dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(4) == 0x08) // still the first command's: not cleared
    chip.writeByte(0x08, register: 4)
    dma.room = .max
    chip.channelChanged()
    chip.service(dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(4) == 0x08)
    #expect(dma.collected == plain)
}

/// With bit 6 of register 6 clear a block would go to or from a drive, and there is none.
@Test func opticalCommandsDoNothingWithoutTheStoreOnlyBit() {
    var chip = OpticalController()
    for mode: UInt8 in [0x00, 0x20, 0x80, 0x81] {
        chip.writeByte(mode, register: 6)
        for command: UInt8 in [0x40, 0x80, 0x00] {
            chip.writeByte(command, register: 7)
            #expect(!chip.wantsService)
        }
    }
    chip.channelChanged()
    #expect(!chip.wantsService && chip.readByte(4) == 0)
    // A command of 0 drops one that is waiting.
    chip.writeByte(0x40, register: 6)
    chip.writeByte(0x40, register: 7)
    #expect(chip.wantsService)
    chip.writeByte(0x00, register: 7)
    #expect(!chip.wantsService)
}
