import Testing
@testable import NeXTDMA

/// The older chip's flush takes a long off a line that then goes on filling: the bytes wrap round
/// the ring and come out in order.
@Test func quadwordKeepsOrderAcrossItsEnd() {
    var line = Quadword(), ram = [UInt8](repeating: 0xEE, count: 24)
    for byte in UInt8(1)...12 { line.append(byte) }
    line.unload(4, into: &ram, at: 0)
    for byte in UInt8(13)...20 { line.append(byte) }
    #expect(line.count == 16)
    line.unload(16, into: &ram, at: 4)
    #expect(Array(ram[0..<20]) == Array(1...20) && ram[20] == 0xEE && line.isEmpty)
}

@Test func quadwordGivesOutWhatIsTakenAndKeepsTheRest() {
    var line = Quadword(), taken: [UInt8] = []
    line.load(16, from: Array(0..<20), at: 3)
    line.giveOut { byte in
        guard taken.count < 5 else { return false }
        taken.append(byte)
        return true
    }
    #expect(taken == [3, 4, 5, 6, 7] && line.count == 11)
    line.giveOut { taken.append($0); return true }
    #expect(taken == Array(3..<19) && line.isEmpty)
}

@Test func quadwordPadsWithZerosNotOldBytes() {
    var line = Quadword(), ram = [UInt8](repeating: 0xEE, count: 16)
    line.load(16, from: [UInt8](repeating: 0xFF, count: 16), at: 0)
    line.empty()
    line.append(9)
    line.pad(to: 16)
    line.unload(16, into: &ram, at: 0)
    #expect(ram == [9] + [UInt8](repeating: 0, count: 15))
}

/// A transfer of no bytes completes its buffer and is not a store: the CPU's caches of main
/// memory have nothing to look at again.
@Test func anEmptyTransferIsNoStore() throws {
    var dma = DMAController(), interrupts: UInt32 = 0, position = 0
    var ram = [UInt8](repeating: 0, count: 64)
    for register in [DMAController.Register.current(.next), .current(.limit)] {
        try dma.writeLong(DMAController.ramBase + 16, channel: .ethernetReceive, register: register, interrupts: &interrupts)
    }
    try dma.writeLong(0x0005_0000, channel: .ethernetReceive, register: .csr, interrupts: &interrupts)
    try dma.ethernetReceive([1, 2, 3], position: &position, ram: &ram, interrupts: &interrupts)
    #expect(position == 0 && interrupts == DMAController.Channel.ethernetReceive.interrupt)
    #expect(dma.memoryStores == 0 && dma.takeStoredSpan() == nil)
}

/// One copy runs through the end of a small bank, its mirror and an empty bank.
@Test func aRunIsCopiedInPiecesAcrossMirrorsAndEmptyBanks() throws {
    var port = MemoryPort()
    let banks = try RAMBanks(megabytes: [4, 0, 16, 16], color: false, turbo: false)
    port.banks = banks
    var ram = [UInt8](repeating: 0, count: banks.addressBytes)
    let size = 4 << 20, bytes = (0..<(size + 32)).map { UInt8(truncatingIfNeeded: $0 &* 7 ^ $0 >> 9) }
    let start = banks.windowBytes - size - 16
    port.put(bytes[...], at: start, in: &ram)
    #expect(Array(ram[(size - 16)..<size]) == Array(bytes[size..<(size + 16)]))
    #expect(Array(ram[0..<(size - 16)]) == Array(bytes[16..<size]))
    #expect(port.stores == 2 && port.takeWritten() == 0..<size)
    var back: [UInt8] = []
    port.append((banks.windowBytes - 4)..<(banks.windowBytes + 4), of: ram, to: &back)
    #expect(back == Array(ram[(size - 4)..<size]) + [5, 0, 0, 0])
}
