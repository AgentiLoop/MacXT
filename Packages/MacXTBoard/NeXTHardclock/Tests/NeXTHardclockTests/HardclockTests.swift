import Testing
@testable import NeXTHardclock

/// Drives a `Hardclock` the way the board does: by absolute address, with a shared
/// interrupt-status word that also carries bits belonging to other devices.
private struct Bench {
    var clock = Hardclock()
    var status: UInt32 = 0x0000_0101      // foreign bits that must never be disturbed

    static let base: UInt32 = 0x0201_6000

    mutating func poke(_ offset: UInt32, _ byte: UInt8, at t: UInt64) {
        let port = try! #require(Hardclock.register(Self.base + offset))
        clock.writeByte(byte, register: port, now: t, interrupts: &status)
    }

    mutating func peek(_ offset: UInt32, at t: UInt64) -> UInt8 {
        let port = try! #require(Hardclock.register(Self.base + offset))
        return clock.readByte(port, now: t, interrupts: &status)
    }

    mutating func count(at t: UInt64) -> UInt16 {
        UInt16(peek(0, at: t)) << 8 | UInt16(peek(1, at: t))
    }

    mutating func tick(to t: UInt64) { clock.advance(now: t, interrupts: &status) }

    var pending: Bool { status & Hardclock.interrupt != 0 }
    var foreignIntact: Bool { status & ~Hardclock.interrupt == 0x0000_0101 }
}

@Suite("NeXT hardclock")
struct HardclockBehaviour {
    @Test("Decodes ports 0, 1 and 4 in every 8-byte stride of its window",
          arguments: [
              (UInt32(0x0201_6000), Optional(0)),
              (0x0201_6001, 1),
              (0x0201_6002, nil),
              (0x0201_6004, 4),
              (0x0201_7FF8, 0),
              (0x0201_7FFC, 4),
              (0x0201_8000, nil),
              (0x0201_5FFF, nil),
          ])
    func decode(address: UInt32, expected: Int?) {
        #expect(Hardclock.register(address) == expected)
    }

    @Test("Counts down without consuming on read, interrupts, then reloads")
    func periodic() {
        var bench = Bench()
        bench.poke(0, 0x00, at: 0)
        bench.poke(1, 0x10, at: 0)
        bench.poke(4, 0xC0, at: 100)                 // run + strobe
        #expect(bench.clock.deadline == 116)

        #expect(bench.peek(0, at: 104) == 0)
        #expect(bench.peek(1, at: 104) == 12)
        #expect(bench.count(at: 104) == 12)          // repeated reads do not count twice

        bench.tick(to: 115)
        #expect(!bench.pending)
        #expect(bench.clock.deadline == 116)

        bench.tick(to: 116)
        #expect(bench.pending)
        #expect(bench.clock.deadline == 132)

        #expect(bench.peek(4, at: 116) == 0x80)      // strobe is never retained
        #expect(!bench.pending)                      // control read acknowledges
        #expect(bench.foreignIntact)
    }

    @Test("Stopping freezes the remainder; reset refills but keeps the reload value")
    func stopAndReset() {
        var bench = Bench()
        bench.poke(1, 0x10, at: 0)
        bench.poke(4, 0xC0, at: 0)
        bench.poke(4, 0x00, at: 4)
        #expect(bench.clock.deadline == nil)
        #expect(bench.count(at: 50) == 12)

        bench.clock.reset()
        #expect(bench.count(at: 50) == 0xFFFF)

        bench.poke(4, 0xC0, at: 60)
        #expect(bench.clock.deadline == 76)
        #expect(bench.foreignIntact)
    }
}
