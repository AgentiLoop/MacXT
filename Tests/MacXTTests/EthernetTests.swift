import NeXTDMA
import MB8795Ethernet
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the non-Turbo MB8795 with no network attached.
private func ethernetROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func ethernetRegistersThroughThe68040Mirror() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040)
    // The write the Rev 2.5 v66 ROM makes at $01007D42.
    try bus.writeByte(0x80, at: 0x0210_6006)
    #expect(try bus.readByte(at: 0x0200_6000) == 0x80) // transmitter ready
    #expect(try bus.readByte(at: 0x0200_6006) == 0)    // the reset register is write only
    for (index, byte) in [0x00, 0x00, 0x0F, 0x12, 0x34, 0x56].enumerated() {
        try bus.writeByte(UInt8(byte), at: 0x0200_6008 + UInt32(index))
    }
    #expect(try bus.readByte(at: 0x0200_600B) == 0x12)
    #expect(try bus.readByte(at: 0x0200_600F) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_602B) } // sixteen registers, once
    try bus.writeByte(0xFF, at: 0x0200_6003)
    #expect(try bus.readByte(at: 0x0200_6003) == 0x9F)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_6015) } // outside the register block
}

@Test func ethernetTransmitInterruptFollowsMask() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040)
    try bus.writeLong(0x0000_0400, at: 0x0200_7800)
    try bus.writeByte(0xFF, at: 0x0200_6001)
    #expect(try bus.readByte(at: 0x0200_6001) == 0xAF)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x400 != 0) // ready & ready mask
    #expect(bus.interruptLevel == 3)
    try bus.writeByte(0x80, at: 0x0200_6000)                 // ready bit is read-only
    #expect(try bus.readByte(at: 0x0200_6000) == 0x80)
    try bus.writeByte(0x00, at: 0x0200_6001)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x400 == 0)
}

// The transmit and receive DMA paths with loopback.
@Test func ethernetLoopbackMovesAFrameByDMA() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040)
    let frame: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + (0..<54).map { UInt8($0) }
    for (index, byte) in frame.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
    try bus.writeByte(0x02, at: 0x0200_6005)                 // receive broadcast/multicast
    try bus.writeLong(0x0400_2000, at: 0x0200_4150)          // RX next
    try bus.writeLong(0x0400_2100, at: 0x0200_4154)          // RX limit
    try bus.writeLong(0x0001_0000, at: 0x0200_0150)          // RX enable
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)          // TX next
    // The DMA buffer goes out minus 15 bytes, so the buffer runs 15 past the frame.
    try bus.writeLong(0x8400_1000 + UInt32(frame.count + 15), at: 0x0200_4114) // TX limit + EOP
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)          // TX enable
    try bus.writeByte(0x00, at: 0x0200_6006)                 // leave reset
    for _ in 0..<20_000 { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_0110) & 0x0900_0000 == 0x0800_0000) // TX complete, disabled
    #expect(try bus.longRead(at: 0x0200_0150) & 0x0800_0000 != 0)           // RX complete
    #expect(try bus.longRead(at: 0x0200_4144) == 0x0400_2040)               // RX saved limit: 64 bytes
    #expect(try bus.readByte(at: 0x0200_6002) & 0x80 != 0)                  // packet OK
    #expect(try bus.readByte(at: 0x0200_6000) & 0x20 != 0)                  // TX received
    for (index, byte) in frame.enumerated() { #expect(try bus.readByte(at: 0x0400_2000 + UInt32(index)) == byte) }
    #expect(try bus.longRead(at: 0x0200_7000) & 0x1800_0000 == 0x1800_0000) // both DMA interrupts
}

// With nothing attached the frame is gone all the same. On the twisted pair the chip reports nothing;
// on the thin wire, open then, it collides sixteen times, which NeXT's kernel looks for there.
@Test(arguments: [false, true]) func ethernetTransmitWithNothingAttached(twistedPair: Bool) throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040)
    try bus.writeByte(0x02, at: 0x0200_6004)                 // disable loopback
    if twistedPair { try bus.writeByte(0x90, at: 0x020C_0034) }
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)
    try bus.writeLong(0x8400_1040, at: 0x0200_4114)
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)
    try bus.writeByte(0x00, at: 0x0200_6006)
    for _ in 0..<5_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6000) == (twistedPair ? 0x80 : 0x82))
    #expect(try bus.longRead(at: 0x0200_0110) & 0x0900_0000 == 0x0800_0000) // TX complete, disabled
}

@Test(arguments: MachineType.allCases)
func ethernetResetDiscardsPendingLoopback(board: MachineType) throws {
    var ethernet = Ethernet()
    ethernet.turbo = board.isTurbo
    var dma = DMAController()
    dma.turbo = board.isTurbo
    var interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0xFF, count: 4096)
    ethernet.writeByte(board.isTurbo ? 0x83 : 3, at: 0x0200_6005, interrupts: &interrupts)
    ethernet.writeByte(board.isTurbo ? 0x82 : 0, at: 0x0200_6004, interrupts: &interrupts)
    ethernet.writeByte(0, at: 0x0200_6006, interrupts: &interrupts)
    try dma.writeLong(0x0400_0000, channel: .ethernetTransmit, register: .current(.next), interrupts: &interrupts)
    try dma.writeLong(0x8400_0000 + (board.isTurbo ? 60 : 75), channel: .ethernetTransmit, register: .current(.limit), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: .ethernetTransmit, register: .csr, interrupts: &interrupts)
    _ = try ethernet.attend(link: .loopback, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    ethernet.writeByte(0x80, at: 0x0200_6006, interrupts: &interrupts)
    ethernet.writeByte(0, at: 0x0200_6006, interrupts: &interrupts)
    try dma.writeLong(0x0400_0100, channel: .ethernetReceive, register: .current(.next), interrupts: &interrupts)
    try dma.writeLong(0x0400_0200, channel: .ethernetReceive, register: .current(.limit), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: .ethernetReceive, register: .csr, interrupts: &interrupts)
    _ = try ethernet.attend(link: .loopback, now: 500, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(dma.longRead(channel: .ethernetReceive, register: .current(.next)) == 0x0400_0100)
    #expect(ethernet.readByte(at: 0x0200_6002)! & 0x80 == 0)
}

@Test(arguments: MachineType.allCases)
func ethernetDMAFaultDoesNotConsumeQueuedDescriptor(board: MachineType) throws {
    var dma = DMAController()
    dma.turbo = board.isTurbo
    var interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0, count: 256)
    for channel: DMAController.Channel in [.ethernetTransmit, .ethernetReceive] {
        try dma.writeLong(0x0500_0000, channel: channel, register: .current(.next), interrupts: &interrupts)
        try dma.writeLong(0x0500_0100, channel: channel, register: .current(.limit), interrupts: &interrupts)
        try dma.writeLong(0x0400_0000, channel: channel, register: .current(.start), interrupts: &interrupts)
        try dma.writeLong(0x0400_0100, channel: channel, register: .current(.stop), interrupts: &interrupts)
        try dma.writeLong(0x0003_0000, channel: channel, register: .csr, interrupts: &interrupts)
        if channel == .ethernetTransmit {
            var frame: [UInt8] = []
            #expect(dma.ethernetTransmit(into: &frame, ram: ram, interrupts: &interrupts) == false)
            #expect(frame.isEmpty)
        } else {
            var position = 0
            try dma.ethernetReceive([UInt8](repeating: 0, count: 64), position: &position,
                                   ram: &ram, interrupts: &interrupts)
            #expect(position == 0)
        }
        #expect(dma.longRead(channel: channel, register: .current(.next)) == 0x0500_0000)
        #expect(dma.longRead(channel: channel, register: .csr) & 0x1B00_0000 == 0x1A00_0000)
    }
}

@Test(arguments: MachineType.allCases)
func ethernetPartialTransmitFaultDiscardsFrame(board: MachineType) throws {
    var ethernet = Ethernet()
    ethernet.turbo = board.isTurbo
    var dma = DMAController()
    dma.turbo = board.isTurbo
    var interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0xFF, count: 256)
    ethernet.writeByte(board.isTurbo ? 0x83 : 3, at: 0x0200_6005, interrupts: &interrupts)
    ethernet.writeByte(board.isTurbo ? 0x82 : 0, at: 0x0200_6004, interrupts: &interrupts)
    ethernet.writeByte(0, at: 0x0200_6006, interrupts: &interrupts)
    try dma.writeLong(0x0400_00C0, channel: .ethernetTransmit, register: .current(.next), interrupts: &interrupts)
    try dma.writeLong(0x8400_0120, channel: .ethernetTransmit, register: .current(.limit), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: .ethernetTransmit, register: .csr, interrupts: &interrupts)
    _ = try ethernet.attend(link: .loopback, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(ethernet.readByte(at: 0x0200_6000)! & 8 != 0)
    try dma.writeLong(0x0400_0000, channel: .ethernetReceive, register: .current(.next), interrupts: &interrupts)
    try dma.writeLong(0x0400_0080, channel: .ethernetReceive, register: .current(.limit), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: .ethernetReceive, register: .csr, interrupts: &interrupts)
    _ = try ethernet.attend(link: .loopback, now: 500, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(dma.longRead(channel: .ethernetReceive, register: .current(.next)) == 0x0400_0000)
    #expect(ethernet.readByte(at: 0x0200_6002)! & 0x80 == 0)
}

private final class OneFrame: NetworkAttachment, @unchecked Sendable {
    var frame: [UInt8]?
    init(_ frame: [UInt8]) { self.frame = frame }
    func transmit(_ frame: [UInt8]) {}
    func receive() -> [UInt8]? { defer { frame = nil }; return frame }
}

// Where a received frame ended, as NEXTSTEP 3.3's kernel works it out in `_dma_intr`. A channel
// that went on into a chained buffer ($0407C832 to $0407C864): the saved limit, which a turbo
// board has at $02004050. A channel that stopped ($0407CB2E to $0407CB62): next, and on a turbo
// board next less sixteen plus the four bits of the controller's register 7.
@Test(arguments: MachineType.allCases, [false, true])
func whereAReceivedFrameEndedIsWhereTheKernelLooksForIt(board: MachineType, chained: Bool) throws {
    for length in [60, 64, 75, 1514] {
        var ethernet = Ethernet(), dma = DMAController(), interrupts: UInt32 = 0
        var ram = [UInt8](repeating: 0, count: 8192)
        ethernet.turbo = board.isTurbo
        dma.turbo = board.isTurbo
        let node: [UInt8] = [0, 0, 0x0F, 1, 2, 3]
        ethernet.network = OneFrame(node + [UInt8](repeating: 0x5A, count: length - 6))
        ethernet.writeByte(board.isTurbo ? 0xA2 : 1, at: 0x0200_6005, interrupts: &interrupts)
        ethernet.writeByte(board.isTurbo ? 4 : 0, at: 0x0200_6004, interrupts: &interrupts)
        for (index, byte) in node.enumerated() { ethernet.writeByte(byte, at: 0x0200_6008 + UInt32(index), interrupts: &interrupts) }
        ethernet.writeByte(0, at: 0x0200_6006, interrupts: &interrupts)
        let buffer: UInt32 = 0x0400_0100, following: UInt32 = 0x0400_1000
        try dma.writeLong(buffer, channel: .ethernetReceive, register: .current(.next), interrupts: &interrupts)
        try dma.writeLong(buffer + 1504 + 32, channel: .ethernetReceive, register: .current(.limit), interrupts: &interrupts)
        try dma.writeLong(following, channel: .ethernetReceive, register: .current(.start), interrupts: &interrupts)
        try dma.writeLong(following + 1504 + 32, channel: .ethernetReceive, register: .current(.stop), interrupts: &interrupts)
        try dma.writeLong(chained ? 0x0007_0000 : 0x0005_0000, channel: .ethernetReceive, register: .csr, interrupts: &interrupts)
        _ = try ethernet.attend(link: .network, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)

        // The frame with its four bytes of CRC.
        let end = buffer + UInt32(length) + 4
        let next = dma.longRead(channel: .ethernetReceive, register: .current(.next))
        let found: UInt32
        if chained {
            #expect(dma.longRead(channel: .ethernetReceive, register: .csr) & 0x1B00_0000 == 0x0900_0000)
            #expect(next == following)
            found = board.isTurbo ? dma.rxLimit : dma.longRead(channel: .ethernetReceive, register: .saved(.limit))
        } else {
            #expect(dma.longRead(channel: .ethernetReceive, register: .csr) & 0x1B00_0000 == 0x0800_0000)
            let register7 = UInt32(ethernet.readByte(at: 0x0200_6007)!)
            found = board.isTurbo ? next &+ (register7 | 0xFFFF_FFF0) : next
            if !board.isTurbo { #expect(register7 == 0) }
        }
        #expect(found == end)
    }
}
