import Foundation
import Testing
import NeXTDMA

/// Moves `ram.count - 64` bytes through the SCSI channel in each direction, and the same
/// through the DSP channel a byte at a time; returns a checksum.
private func traffic(_ ram: inout [UInt8]) throws -> Int {
    var dma = DMAController(), interrupts: UInt32 = 0
    let span = UInt32(ram.count - 64)
    var checksum = 0
    // Device to memory.
    try dma.writeLong(DMAController.ramBase, channel: 0, register: .current(0), interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + span, channel: 0, register: .current(1), interrupts: &interrupts)
    try dma.writeLong(0x0005_0000, channel: 0, register: .csr, interrupts: &interrupts)   // enable, read
    var source: UInt8 = 0
    while dma.longRead(channel: 0, register: .csr) & 0x0800_0000 == 0 {
        _ = try dma.scsiReceive(nextByte: { source &+= 7; return source }, ram: &ram, interrupts: &interrupts)
    }
    // Memory to device.
    try dma.writeLong(0x0010_0000, channel: 0, register: .csr, interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase, channel: 0, register: .current(0), interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + span, channel: 0, register: .current(1), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: 0, register: .csr, interrupts: &interrupts)
    while dma.longRead(channel: 0, register: .csr) & 0x0800_0000 == 0 {
        _ = try dma.scsiSend(accept: { checksum &+= Int($0); return true }, ram: ram, interrupts: &interrupts)
    }
    // DSP, a byte at a time each way.
    for toMemory in [true, false] {
        try dma.writeLong(0x0010_0000, channel: 6, register: .csr, interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase, channel: 6, register: .current(0), interrupts: &interrupts)
        try dma.writeLong(DMAController.ramBase + span, channel: 6, register: .current(1), interrupts: &interrupts)
        try dma.writeLong(0x0001_0000, channel: 6, register: .csr, interrupts: &interrupts)
        while dma.dspReady {
            let (byte, _) = dma.dspByte(0x3C, toMemory: toMemory, ram: &ram, interrupts: &interrupts)
            checksum &+= Int(byte)
        }
    }
    for (i, byte) in ram.enumerated() { checksum &+= Int(byte) &* (i & 255 + 1) }
    return checksum &+ Int(interrupts)
}

@Test func dmaTrafficChecksumIsStable() throws {
    var ram = [UInt8](repeating: 0, count: 4096 + 64)
    let checksum = try traffic(&ram)
    print("DMA TRAFFIC CHECKSUM \(checksum)")
    #expect(checksum == 100_505_600)
}

/// The register decode as a plain search over the channel table, for comparison.
private func searchedRegister(at address: UInt32) -> String? {
    let ports: [(base: UInt32, saved: Bool, initial: Bool)] = [
        (0x010, true, true), (0x040, true, true), (0x050, false, true), (0x080, true, true),
        (0x090, false, true), (0x0C0, false, false), (0x0D0, false, true), (0x110, true, true),
        (0x150, true, true), (0x180, false, false), (0x1C0, false, true), (0x1D0, false, true),
    ]
    guard (0x0200_0000 ..< 0x0202_0000).contains(address), address & 3 == 0 else { return nil }
    let offset = (address - 0x0200_0000) & 0x1EFFF
    for (c, port) in ports.enumerated() {
        let pointerBase = 0x4000 + port.base
        if offset == port.base { return "\(c) csr" }
        if (pointerBase ..< pointerBase + 16).contains(offset) { return "\(c) current \((offset - pointerBase) / 4)" }
        if port.saved, (pointerBase - 16 ..< pointerBase).contains(offset) { return "\(c) saved \((offset - (pointerBase - 16)) / 4)" }
        if port.initial, offset == 0x4200 + port.base { return "\(c) initial" }
    }
    return nil
}

private func describe(_ slot: (channel: Int, register: DMAController.Register)?) -> String? {
    guard let slot else { return nil }
    switch slot.register {
    case .csr: return "\(slot.channel) csr"
    case let .current(i): return "\(slot.channel) current \(i)"
    case let .saved(i): return "\(slot.channel) saved \(i)"
    case .initial: return "\(slot.channel) initial"
    }
}

@Test func dmaRegisterDecodeMatchesTheChannelTableEverywhere() {
    for address in stride(from: UInt32(0x01FF_FFF0), to: 0x0202_0010, by: 1) {
        #expect(describe(DMAController.register(at: address)) == searchedRegister(at: address))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DMA_BENCHMARK"] == "1"))
func dmaBenchmark() throws {
    var ram = [UInt8](repeating: 0, count: (4 << 20) + 64)
    var start = ProcessInfo.processInfo.systemUptime
    let checksum = try traffic(&ram)
    let moved = ProcessInfo.processInfo.systemUptime - start
    start = ProcessInfo.processInfo.systemUptime
    var found = 0
    for _ in 0..<20 {
        for address in stride(from: UInt32(0x0200_0000), to: 0x0200_8000, by: 4) {
            if let slot = DMAController.register(at: address) { found &+= slot.channel + 1 }
        }
    }
    let decoded = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "DMA BENCH traffic %.6f s checksum %d, register decode %.6f s found %d", moved, checksum, decoded, found))
}
