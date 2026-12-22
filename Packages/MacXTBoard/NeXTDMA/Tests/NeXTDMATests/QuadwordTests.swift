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

/// A device that moves sixteen bytes at once moves the same bytes as one that moves them singly,
/// from a buffer off a line and with bytes left over.
@Test func sixteenAtOnceIsTheSameAsOneByOne() throws {
    func start(_ dma: inout DMAController, _ interrupts: inout UInt32, toMemory: Bool) throws {
        try dma.writeLong(0x0010_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 4, channel: .scsi, register: .nextInitbuf, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 64, channel: .scsi, register: .current(.limit), interrupts: &interrupts)
        try dma.writeLong(toMemory ? 0x0005_0000 : 0x0001_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
    }
    var dma = DMAController(), interrupts: UInt32 = 0, ram = [UInt8](repeating: 0, count: 64)
    try start(&dma, &interrupts, toMemory: true)
    var device = Array(UInt8(1)...60)[...]
    for limit in [5, 16, 3, 16, 16, 16, 16] {
        _ = try dma.scsiReceive(nextBytes: { room in
            var bytes = SIMD16<UInt8>.zero
            let count = min(room, limit, device.count)
            for index in 0..<count { bytes[index] = device.removeFirst() }
            return (bytes, count)
        }, ram: &ram, interrupts: &interrupts)
    }
    #expect(Array(ram[4...]) == Array(1...60) && interrupts == DMAController.Channel.scsi.interrupt)

    try start(&dma, &interrupts, toMemory: false)
    var sent: [UInt8] = []
    for limit in [5, 0, 9, 16, 1, 16, 16, 16] {
        _ = try dma.scsiSend(acceptBytes: { bytes, count in
            for index in 0..<min(count, limit) { sent.append(bytes[index]) }
            return min(count, limit)
        }, ram: ram, interrupts: &interrupts)
    }
    #expect(sent == Array(1...60) && dma.longRead(channel: .scsi, register: .csr) == 0x0800_0000)
}

/// The floppy's two calls for sixteen bytes at once: a buffer off a line, bytes that come in two
/// parts, and a line left over that is given out next time.
@Test func theFloppyMovesLinesAsItMovesBytes() throws {
    var dma = DMAController(), interrupts: UInt32 = 0, ram = [UInt8](repeating: 0, count: 64)
    func start(toMemory: Bool) throws {
        try dma.writeLong(0x0010_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 4, channel: .scsi, register: .nextInitbuf, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + 48, channel: .scsi, register: .current(.limit), interrupts: &interrupts)
        try dma.writeLong(toMemory ? 0x0005_0000 : 0x0001_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
    }
    try start(toMemory: true)
    var device = Array(UInt8(1)...50)[...]
    for part in [20, 30] {
        var left = part
        try dma.floppyToMemory(nextBytes: { room in
            var bytes = SIMD16<UInt8>.zero
            let count = min(room, left)
            for index in 0..<count { bytes[index] = device.removeFirst() }
            left -= count
            return (bytes, count)
        }, ram: &ram, interrupts: &interrupts)
    }
    #expect(Array(ram[4..<48]) == Array(1...44) && ram[48] == 0 && device.count == 6)
    #expect(interrupts == DMAController.Channel.scsi.interrupt)

    try start(toMemory: false)
    var sent: [UInt8] = []
    for part in [4, 21, 19] {
        var left = part
        try dma.floppyFromMemory(acceptBytes: { bytes, count in
            let taken = min(count, left)
            for index in 0..<taken { sent.append(bytes[index]) }
            left -= taken
            return taken
        }, ram: ram, interrupts: &interrupts)
    }
    #expect(sent == Array(1...44) && dma.longRead(channel: .scsi, register: .csr) == 0x0800_0000)
}
