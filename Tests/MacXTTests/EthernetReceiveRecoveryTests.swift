import Foundation
import Testing
import NeXTDMA
import MB8795Ethernet

// Adapted from MacXT2's EthernetReceiveFaultTests. MacXT saves the completed
// frame's end in saved.limit (without EOP), and CLRCOMPLETE is conditional.
private final class RecoveryNetwork: NetworkAttachment, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[UInt8]]
    init(_ frames: [[UInt8]]) { self.frames = frames }
    var pending: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return frames }
    func transmit(_ frame: [UInt8]) {}
    func receive() -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        return frames.isEmpty ? nil : frames.removeFirst()
    }
}

private struct ReceiveRecoveryHost {
    var ethernet = Ethernet(), dma = DMAController()
    var interrupts: UInt32 = 0
    /// Each service comes long enough after the one before for a frame to have crossed the wire.
    var microseconds: UInt64 = 0
    var ram = [UInt8](repeating: 0xA5, count: 512)
    let network: RecoveryNetwork
    let base = DMAController.ramBase

    init(turbo: Bool, frames: [[UInt8]]) {
        network = RecoveryNetwork(frames)
        ethernet.network = network
        ethernet.turbo = turbo
        dma.turbo = turbo
        ethernet.writeByte(turbo ? 0x83 : 3, at: 5, interrupts: &interrupts)
        ethernet.writeByte(4, at: 4, interrupts: &interrupts)
        ethernet.writeByte(0x80, at: 3, interrupts: &interrupts)
        ethernet.writeByte(0, at: 6, interrupts: &interrupts)
    }
    mutating func write(_ register: DMAController.Register, _ value: UInt32) throws {
        try dma.writeLong(value, channel: .ethernetReceive, register: register, interrupts: &interrupts)
    }
    func read(_ register: DMAController.Register) -> UInt32 {
        dma.longRead(channel: .ethernetReceive, register: register)
    }
    mutating func service() throws {
        microseconds += 2000
        _ = try ethernet.attend(link: .network, now: microseconds, dma: &dma, ram: &ram, interrupts: &interrupts)
    }
    mutating func rearm() throws {
        try write(.csr, 0x0014_0000)
        #expect(read(.csr) == 0x0400_0000)
        #expect(interrupts & DMAController.Channel.ethernetReceive.interrupt == 0)
        try write(.current(.next), base + 128)
        try write(.current(.limit), base + 256)
        try write(.csr, 0x0005_0000)
    }
    mutating func verifyRecovery(_ frame: [UInt8]) throws {
        try service()
        #expect(network.pending.isEmpty)
        #expect(Array(ram[128..<188]) == frame)
        // Compare the complete frame, including FCS, against a fault-free receive.
        var control = ReceiveRecoveryHost(turbo: dma.turbo, frames: [frame])
        try control.rearm()
        try control.service()
        #expect(Array(ram[128..<192]) == Array(control.ram[128..<192]))
        #expect(Array(ram[192..<256]) == [UInt8](repeating: 0xA5, count: 64))
        // The channel stopped with the frame. A turbo board's next is then at the end of the quad
        // longword the frame ended in, here the one after the frame, and its kernel takes sixteen
        // off again and adds register 7 (NeXTDMA's specification, 3.6).
        #expect(read(.current(.next)) == base + (dma.turbo ? 208 : 192) && dma.rxLimit == base + 192)
        if dma.turbo { #expect(ethernet.readByte(at: 7) == 0) }
        #expect(read(.csr) == 0x0C00_0000)
        #expect(interrupts == DMAController.Channel.ethernetReceive.interrupt | Ethernet.rxIRQ)
    }
}

@Suite struct EthernetReceiveRecoveryTests {
    @Test(arguments: [false, true], [false, true])
    func faultResetAndQueuedFrame(turbo: Bool, chained: Bool) throws {
        let frames = [UInt8(0x31), 0x72].map { [UInt8](repeating: $0, count: 60) }
        var host = ReceiveRecoveryHost(turbo: turbo, frames: frames)
        try host.write(.current(.next), host.base + 512)
        try host.write(.current(.limit), host.base + 640)
        try host.write(.current(.start), host.base + 128)
        try host.write(.current(.stop), host.base + 256)
        try host.write(.csr, chained ? 0x0007_0000 : 0x0005_0000)
        try host.service()
        let faultState: UInt32 = chained ? 0x1E00_0000 : 0x1C00_0000
        #expect(host.read(.csr) == faultState)
        #expect(host.dma.rxLimit == 0)
        #expect(host.interrupts == DMAController.Channel.ethernetReceive.interrupt)
        #expect(host.ethernet.readByte(at: 2) == 1) // overflow, not packet OK
        // The second frame is on the wire and stays there while the channel is faulted.
        for _ in 0..<3 { try host.service() }
        #expect(host.read(.current(.next)) == host.base + 512)
        #expect(host.read(.current(.start)) == host.base + 128)
        #expect(host.read(.current(.stop)) == host.base + 256)
        #expect(host.ram == [UInt8](repeating: 0xA5, count: 512))
        try host.rearm()
        try host.verifyRecovery(frames[1])
    }

    @Test(arguments: [false, true], [0, 16])
    func chainedFaultPreservesCompletion(turbo: Bool, prefix: Int) throws {
        let frames = [UInt8(0x31), 0x72, 0x53].map { [UInt8](repeating: $0, count: 60) }
        var host = ReceiveRecoveryHost(turbo: turbo, frames: frames)
        let fault = host.base + 512
        try host.write(.current(.next), host.base)
        try host.write(.current(.limit), host.base + 128)
        try host.write(.current(.start), fault - UInt32(prefix))
        try host.write(.current(.stop), prefix == 0 ? fault + 128 : fault)
        try host.write(.csr, 0x0007_0000)
        try host.service()
        #expect(Array(host.ram[0..<60]) == frames[0])
        let completedFrame = Array(host.ram[0..<64])
        #expect(host.dma.rxLimit == host.base + 64)
        #expect(host.read(.csr) == 0x0D00_0000)
        // Until the driver has answered for the first frame, the second waits on the wire.
        try host.service()
        #expect(host.read(.csr) == 0x0D00_0000 && host.dma.rxLimit == host.base + 64)
        if prefix > 0 {
            // A separate 16-byte descriptor gives a valid prefix before the fault;
            // MacXT validates each receive buffer atomically, not byte by byte.
            try host.write(.current(.start), fault)
            try host.write(.current(.stop), fault + 128)
            try host.write(.csr, 0x000F_0000)
            try host.service()
            #expect(Array(host.ram.suffix(prefix)) == Array(frames[1].prefix(prefix)))
        }
        try host.write(.csr, 0x000C_0000)
        try host.service()
        #expect(host.read(.csr) == 0x1C00_0000)
        #expect(host.read(.current(.next)) == fault)
        #expect(host.dma.rxLimit == host.base + 64)
        #expect(host.ethernet.readByte(at: 2) == 0x81)
        let both = DMAController.Channel.ethernetReceive.interrupt | Ethernet.rxIRQ
        #expect(host.interrupts == both)
        for _ in 0..<3 { try host.service() }
        #expect(Array(host.ram[0..<64]) == completedFrame)
        #expect(Array(host.ram[64..<496]) == [UInt8](repeating: 0xA5, count: 432))
        try host.write(.csr, 0x000C_0000) // stopped CLRCOMPLETE must not acknowledge DMA
        #expect(host.read(.csr) == 0x1C00_0000 && host.interrupts == both)
        try host.rearm() // DMA reset leaves the packet IRQ and saved end intact
        #expect(host.interrupts == Ethernet.rxIRQ && host.dma.rxLimit == host.base + 64)
        try host.verifyRecovery(frames[2])
        host.ethernet.writeByte(0x81, at: 2, interrupts: &host.interrupts)
        #expect(host.interrupts == DMAController.Channel.ethernetReceive.interrupt)
        try host.write(.csr, 0x0014_0000)
        #expect(host.interrupts == 0)
    }
}
