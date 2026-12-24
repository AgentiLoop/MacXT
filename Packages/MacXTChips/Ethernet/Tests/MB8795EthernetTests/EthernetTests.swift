import Testing
import MB8795Ethernet

// The controller against Fujitsu's data sheet, and against what the ROMs were logged to do
// with it (CLEANROOM_SPEC.md, Part 4).

/// A DMA pair that hands over what a test queued and keeps what it is given.
private struct WireDMA: EthernetDMA {
    var rxArmed = true
    var txFault = false
    /// How many bytes of a received frame one call takes.
    var room = Int.max
    var taken: [UInt8] = []
    /// What the transmit channel holds: the bytes of each buffer and its end-of-packet flag.
    var queued: [(bytes: [UInt8], last: Bool)] = []
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws {
        let count = min(room, bytes.count - position)
        taken += bytes[position..<(position + count)]
        position += count
    }
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        guard !queued.isEmpty else { return nil }
        let buffer = queued.removeFirst()
        bytes += buffer.bytes
        return buffer.last
    }
}

private final class Wire: NetworkAttachment, @unchecked Sendable {
    var sent: [[UInt8]] = []
    var arriving: [[UInt8]] = []
    func transmit(_ frame: [UInt8]) { sent.append(frame) }
    func receive() -> [UInt8]? { arriving.isEmpty ? nil : arriving.removeFirst() }
}

private let base: UInt32 = 0x0200_6000
private let broadcast = [UInt8](repeating: 0xFF, count: 6)

@Test func registersOfTheMB8795B() {
    var chip = Ethernet(), interrupts: UInt32 = 0
    #expect(Ethernet.register(base) == 0)
    #expect(Ethernet.register(base + 15) == 15)
    #expect(Ethernet.register(base + 16) == nil)
    #expect(Ethernet.register(base - 1) == nil)
    // Reset: ready for a packet, nothing received.
    #expect(chip.readByte(at: base) == 0x80)
    #expect(chip.readByte(at: base + 2) == 0)
    // A written 1 clears an error bit; ready is only read.
    chip.writeByte(0xFF, at: base, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x80)
    // The masks have "no bit" at 6 and 4, and at 6 and 5.
    chip.writeByte(0xFF, at: base + 1, interrupts: &interrupts)
    chip.writeByte(0xFF, at: base + 3, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 1) == 0xAF)
    #expect(chip.readByte(at: base + 3) == 0x9F)
    // Ready with its mask bit is the transmit interrupt.
    #expect(interrupts == Ethernet.txIRQ)
    chip.writeByte(0x2F, at: base + 1, interrupts: &interrupts)
    #expect(interrupts == 0)
    // The count of collisions in the transmit mode is only read.
    chip.writeByte(0xF2, at: base + 4, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 4) == 0x02)
    chip.writeByte(0x13, at: base + 5, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 5) == 0x13)
    // The reset register is write only; the bit counts and the reserved byte read 0.
    chip.writeByte(0x80, at: base + 6, interrupts: &interrupts)
    for register: UInt32 in [6, 7, 14, 15] { #expect(chip.readByte(at: base + register) == 0) }
    // The node address the Rev 2.5 ROM writes.
    for (index, byte) in [0x00, 0x00, 0x0F, 0x00, 0xF3, 0x02].enumerated() {
        chip.writeByte(UInt8(byte), at: base + 8 + UInt32(index), interrupts: &interrupts)
    }
    #expect((8...13).map { chip.readByte(at: base + $0) } == [0x00, 0x00, 0x0F, 0x00, 0xF3, 0x02])
}

@Test func nothingMovesWhileTheResetLatchIsSet() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    var dma = WireDMA()
    dma.queued = [(broadcast + [UInt8](repeating: 1, count: 54 + 15), true)]
    chip.writeByte(0x02, at: base + 5, interrupts: &interrupts)
    #expect(try chip.io(link: .loopback, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) == nil)
    #expect(dma.queued.count == 1)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    #expect(try chip.io(link: .loopback, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) != nil)
    #expect(dma.queued.isEmpty)
    // Setting the latch again gives up what was under way.
    dma.room = 10
    _ = try chip.io(link: .loopback, now: 100, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0xC0)
    chip.writeByte(0x80, at: base + 6, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x80)
    #expect(chip.readByte(at: base + 2) == 0)
}

// A board reset while its system runs: the turbo boards' software lets the chip go before it writes
// masks and modes, so nothing of the system before may be left to take a frame or interrupt.
@Test func aBoardResetLeavesNothingOfTheSystemBefore() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    var dma = WireDMA()
    let wire = Wire()
    (chip.turbo, chip.network) = (true, wire)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    chip.writeByte(0x04, at: base + 4, interrupts: &interrupts)
    chip.writeByte(0x82, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0x41, at: base + 3, interrupts: &interrupts)
    chip.writeByte(0x8E, at: base + 1, interrupts: &interrupts)
    for register: UInt32 in 8...13 { chip.writeByte(0x12, at: base + register, interrupts: &interrupts) }
    #expect(interrupts == Ethernet.txIRQ)

    chip.reset(interrupts: &interrupts)
    #expect(interrupts == 0)
    #expect([1, 3, 4, 5].map { chip.readByte(at: base + $0) } == [0, 0, 0, 0])
    #expect((8...13).map { chip.readByte(at: base + $0) } == [0, 0, 0, 0, 0, 0])

    // A frame that comes while the chip is held, or before it is on the twisted pair, is not kept.
    wire.arriving = [broadcast + [UInt8](repeating: 1, count: 54)]
    #expect(try chip.io(link: chip.link(twistedPair: false), now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) == nil)
    #expect(wire.arriving.isEmpty)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    wire.arriving = [broadcast + [UInt8](repeating: 1, count: 54)]
    _ = try chip.io(link: chip.link(twistedPair: false), now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(wire.arriving.isEmpty)
    chip.writeByte(0x04, at: base + 4, interrupts: &interrupts)
    chip.writeByte(0x82, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0x41, at: base + 3, interrupts: &interrupts)
    _ = try chip.io(link: chip.link(twistedPair: false), now: 5000, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(dma.taken.isEmpty)
    #expect(interrupts == 0)
}

@Test func whereFramesGo() {
    var chip = Ethernet(), interrupts: UInt32 = 0
    // No network: the twisted pair has nothing on it; the other connector loops back with
    // the LBC bit clear and has nothing on it either.
    #expect(chip.link(twistedPair: true) == .disconnected)
    #expect(chip.link(twistedPair: false) == .loopback)
    chip.writeByte(0x02, at: base + 4, interrupts: &interrupts)
    #expect(chip.link(twistedPair: false) == .disconnected)
    chip.network = Wire()
    #expect(chip.link(twistedPair: true) == .twistedPair)
    chip.writeByte(0x00, at: base + 4, interrupts: &interrupts)
    #expect(chip.link(twistedPair: true) == .twistedPair)

    // The turbo boards' controller chooses by itself: bit 1 loops back, bit 2 is the twisted pair.
    var turbo = Ethernet()
    turbo.turbo = true
    #expect(turbo.link(twistedPair: false) == .disconnected)
    turbo.writeByte(0x04, at: base + 4, interrupts: &interrupts)
    #expect(turbo.link(twistedPair: false) == .disconnected)
    #expect(turbo.readByte(at: base + 6) == 0x40)       // no link on the twisted pair
    turbo.network = Wire()
    #expect(turbo.link(twistedPair: false) == .twistedPair)
    #expect(turbo.readByte(at: base + 6) == 0)
    turbo.writeByte(0x06, at: base + 4, interrupts: &interrupts)
    #expect(turbo.link(twistedPair: false) == .loopback)
}

// The Rev 3.3 ROM takes the twisted pair's bit away and probes the receive status up to ten
// times through a read that survives a bus error; none answered sends it back.
@Test func turboReceiveStatusIsNotAnsweredOnTheOtherConnector() {
    var turbo = Ethernet(), interrupts: UInt32 = 0
    turbo.turbo = true
    turbo.writeByte(0x00, at: base + 4, interrupts: &interrupts)
    #expect(turbo.readByte(at: base + 2) == nil)
    turbo.writeByte(0x04, at: base + 4, interrupts: &interrupts)
    #expect(turbo.readByte(at: base + 2) == 0)
    turbo.writeByte(0x02, at: base + 4, interrupts: &interrupts)
    #expect(turbo.readByte(at: base + 2) == 0)
    turbo.writeByte(0x80, at: base + 4, interrupts: &interrupts)
    #expect(turbo.readByte(at: base + 2) == nil)
    // The MB8795B answers whatever its mode.
    var chip = Ethernet()
    chip.writeByte(0x00, at: base + 4, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 2) == 0)
}

// The frame the Rev 2.5 ROM's test sends itself: 60 bytes behind the channel's 15, flagged
// as the end of the packet; back through the receiver with four bytes of CRC.
@Test func loopbackOnTheMB8795B() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    var dma = WireDMA()
    let frame = broadcast + (0..<54).map { UInt8($0) }
    chip.writeByte(0x02, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0x80, at: base + 3, interrupts: &interrupts)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    dma.queued = [(frame + [UInt8](repeating: 0xEE, count: 15), true)]
    dma.room = 40
    // The frame goes out and is at the receiver; the channel takes 40 bytes of it a pass,
    // and until it is in, the next pass comes after the time of the shortest frame.
    #expect(try chip.io(link: .loopback, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) == 67)
    #expect(try chip.io(link: .loopback, now: 67, dma: &dma, ram: &ram, interrupts: &interrupts) == 67)
    #expect(chip.readByte(at: base) == 0xC0)             // ready, net busy
    #expect(chip.readByte(at: base + 2) == 0)
    #expect(interrupts == 0)
    #expect(try chip.io(link: .loopback, now: 134, dma: &dma, ram: &ram, interrupts: &interrupts) == 1230)
    #expect(dma.taken == frame + [0xE8, 0x27, 0x2A, 0x55]) // Python zlib.crc32 fixture
    #expect(chip.readByte(at: base + 2) == 0x80)         // packet OK
    #expect(chip.readByte(at: base) == 0xA0)             // ready, transmitted packet was received
    #expect(interrupts == Ethernet.rxIRQ)
    chip.writeByte(0xFF, at: base + 2, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 2) == 0)
    #expect(interrupts == 0)
    // The next transmission clears "transmitted packet was received".
    dma.queued = [([0, 0, 0x0F, 0, 0xF3, 9] + [UInt8](repeating: 0, count: 54 + 15), true)]
    _ = try chip.io(link: .loopback, now: 2000, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x80)
}

@Test func aFrameInSeveralBuffersGoesOutAtTheFlaggedOne() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    let wire = Wire()
    chip.network = wire
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    var dma = WireDMA()
    let first = [UInt8](repeating: 1, count: 100), second = [UInt8](repeating: 2, count: 50)
    dma.queued = [(first + [UInt8](repeating: 0, count: 15), false), (second + [UInt8](repeating: 0, count: 15), true)]
    _ = try chip.io(link: .twistedPair, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(wire.sent.isEmpty)
    _ = try chip.io(link: .twistedPair, now: 100, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(wire.sent == [first + second])
}

@Test func transmitFailures() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    chip.writeByte(0x0A, at: base + 1, interrupts: &interrupts)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    var dma = WireDMA()
    // Nothing on the connector: sixteen collisions, and the frame is dropped.
    dma.queued = [([UInt8](repeating: 1, count: 75), true)]
    _ = try chip.io(link: .disconnected, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x82)
    #expect(interrupts == Ethernet.txIRQ)
    chip.writeByte(0x02, at: base, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x80)
    #expect(interrupts == 0)
    // The channel stops with a frame begun: underflow.
    dma.queued = [([UInt8](repeating: 1, count: 75), false)]
    _ = try chip.io(link: .loopback, now: 100, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x80)
    _ = try chip.io(link: .loopback, now: 200, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0x88)
    #expect(interrupts == Ethernet.txIRQ)
}

@Test func aFrameWithNowhereToGoIsLost() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    let wire = Wire()
    chip.network = wire
    chip.writeByte(0x03, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0x01, at: base + 3, interrupts: &interrupts)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    var dma = WireDMA()
    dma.room = 0
    wire.arriving = [[UInt8](repeating: 7, count: 100)]
    _ = try chip.io(link: .twistedPair, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 2) == 0x01)         // overflow
    #expect(chip.readByte(at: base) == 0x80)             // and the net is not busy
    #expect(interrupts == Ethernet.rxIRQ)
}

// The Rev 3.3 ROM's test on a turbo board, as logged: $FF to the transmit status, loopback
// and start in the transmit mode, then it reads the status until bit 7 shows.
@Test func loopbackOnATurboBoard() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    chip.turbo = true
    var dma = WireDMA()
    let frame = broadcast + (0..<54).map { UInt8($0) }
    chip.writeByte(0x80, at: base + 6, interrupts: &interrupts)
    chip.writeByte(0x00, at: base + 6, interrupts: &interrupts)
    chip.writeByte(0xFF, at: base, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0)                // ready is cleared with the rest
    chip.writeByte(0x82, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0x02, at: base + 4, interrupts: &interrupts)
    dma.queued = [(frame, false)]
    // Without the start bit the channel is left alone.
    _ = try chip.io(link: chip.link(twistedPair: false), now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(dma.queued.count == 1)
    chip.writeByte(0x82, at: base + 4, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 4) == 0x82)
    // The channel's bytes are the frame, whole, with or without the flag; ready shows again.
    _ = try chip.io(link: chip.link(twistedPair: false), now: 100, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(chip.readByte(at: base) == 0xC0)
    _ = try chip.io(link: chip.link(twistedPair: false), now: 200, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(dma.taken == frame + [0xE8, 0x27, 0x2A, 0x55]) // Python zlib.crc32 fixture
    #expect(chip.readByte(at: base) == 0xA0)
    #expect(chip.readByte(at: base + 2) == 0x80)
    #expect(chip.readByte(at: base + 5) == 0x82)
    // Every bit of the masks is kept: NeXT's kernels write $8E and $41.
    chip.writeByte(0x41, at: base + 3, interrupts: &interrupts)
    #expect(chip.readByte(at: base + 3) == 0x41)
}

@Test func shortFramesArePaddedAndCarryFourMoreBytes() throws {
    // Independent fixtures: Python zlib.crc32(frame + bytes(max(0, 60 - len(frame)))),
    // serialized with to_bytes(4, 'little'). No production checksum helper is used.
    let lengths = [14, 59, 60, 61, 1514]
    let checksums: [[UInt8]] = [[0x0B, 0x7B, 0x76, 0x8B], [0xB3, 0x30, 0xCF, 0x4D],
                              [0x34, 0x4C, 0xA0, 0x62], [0x65, 0xF7, 0xBC, 0xAB],
                              [0xD6, 0x4D, 0xDA, 0x8F]]
    var fixtures: [(frame: [UInt8], crc: [UInt8])] = zip(lengths, checksums).map { length, crc in
        ((0..<length).map { UInt8(truncatingIfNeeded: $0 + 1) }, crc)
    }
    fixtures += [([UInt8](repeating: 0, count: 60), [0x08, 0x89, 0x12, 0x04]),
                 ([UInt8](repeating: 255, count: 60), [0x4D, 0xF1, 0x8C, 0xF4]),
                 ((0..<256).map { UInt8($0) }, [0x73, 0x8C, 0x05, 0x29])]
    for turbo in [false, true] {
        for loopback in [false, true] {
            for (frame, crc) in fixtures {
                var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
                chip.turbo = turbo
                let wire = Wire()
                chip.network = wire
                chip.writeByte(turbo ? 0x83 : 0x03, at: base + 5, interrupts: &interrupts)
                chip.writeByte(0x80, at: base + 3, interrupts: &interrupts)
                chip.writeByte(loopback ? (turbo ? 0x82 : 0) : 0x04, at: base + 4, interrupts: &interrupts)
                chip.writeByte(0, at: base + 6, interrupts: &interrupts)
                let padded = frame + [UInt8](repeating: 0, count: max(0, 60 - frame.count))
                let expected = padded + crc
                var dma = WireDMA()
                // Split within the checksum: packet completion must wait for its last bytes.
                dma.room = padded.count + 2
                let link = chip.link(twistedPair: !loopback)
                if loopback {
                    dma.queued = [(frame + [UInt8](repeating: 0xEE, count: turbo ? 0 : 15), true)]
                    _ = try chip.io(link: link, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts)
                } else {
                    wire.arriving = [frame]
                }
                _ = try chip.io(link: link, now: 100, dma: &dma, ram: &ram, interrupts: &interrupts)
                #expect(dma.taken == Array(expected.prefix(padded.count + 2)))
                #expect(chip.readByte(at: base + 2) == 0)
                #expect(interrupts == 0)
                _ = try chip.io(link: link, now: 200, dma: &dma, ram: &ram, interrupts: &interrupts)
                #expect(dma.taken == expected)
                #expect(chip.readByte(at: base + 2) == 0x80)
                #expect(interrupts == Ethernet.rxIRQ)
                #expect(wire.sent.isEmpty)
                #expect(wire.arriving.isEmpty)
            }
        }
    }
}

// MacXT's own: a pass no sooner than the longest frame lasts on a wire of the speed chosen,
// a quiet link looked at less and less often.
@Test func timeBetweenPasses() throws {
    for (speed, ticksPerFrame) in [(10, 1230), (100, 123), (1000, 12), (2500, 4)] {
        var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
        let wire = Wire()
        chip.network = wire
        chip.megabitsPerSecond = speed
        #expect(chip.pace == ticksPerFrame)
        chip.writeByte(0x03, at: base + 5, interrupts: &interrupts)
        chip.writeByte(0, at: base + 6, interrupts: &interrupts)
        var dma = WireDMA()
        wire.arriving = [[UInt8](repeating: 7, count: 100)]
        #expect(try chip.io(link: .twistedPair, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) == ticksPerFrame)
        var waits: [Int] = []
        for _ in 0..<9 {
            waits.append(try chip.io(link: .twistedPair, now: 0, dma: &dma, ram: &ram, interrupts: &interrupts) ?? -1)
        }
        let limit = max(ticksPerFrame, 500)
        #expect(waits == (1...9).map { min(limit, ticksPerFrame << $0) })
    }
}

// A fast link is not asked for frames while the receive channel has no buffer ready.
@Test func aFastLinkWaitsForReceiveBuffers() throws {
    var chip = Ethernet(), interrupts: UInt32 = 0, ram: [UInt8] = []
    let wire = Wire()
    chip.network = wire
    chip.megabitsPerSecond = 100
    chip.writeByte(0x03, at: base + 5, interrupts: &interrupts)
    chip.writeByte(0, at: base + 6, interrupts: &interrupts)
    var dma = WireDMA()
    dma.rxArmed = false
    wire.arriving = [[UInt8](repeating: 7, count: 100)]
    for now: UInt64 in [1000, 1100, 1499] {
        _ = try chip.io(link: .twistedPair, now: now, dma: &dma, ram: &ram, interrupts: &interrupts)
        #expect(wire.arriving.count == 1)
    }
    _ = try chip.io(link: .twistedPair, now: 1500, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(wire.arriving.isEmpty)
}
