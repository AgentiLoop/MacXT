import Foundation

extension NeXTBus {
    /// MacXT runs the boards at 50 MHz, or 66 MHz on Turbo boards, but the NeXTSTEP 3.3 and
    /// OPENSTEP 4.2 kernels read the speed code of a 25 MHz or 33 MHz board. Once `m68k_init`
    /// has stored that speed in `cpu_clk` and in `machine_slot[0]`'s clock, both are rewritten
    /// in RAM, so hostinfo and the Workspace report the speed MacXT runs. Nothing on disk is
    /// written.
    mutating func reportBoardClock() {
        let (board, running) = (turbo ? 33 : 25, UInt8(Self.cpuFrequencyMHz(turbo: turbo)))
        let window = min(ram.count, 0x20_0000)
        if let slot = boardClock, slot + 0x20 <= window,
           ram[slot + 0x1C..<slot + 0x20].elementsEqual([0, 0, 0, running]) { return }
        // m68k_init's turbo branch, present in every kernel, names cpu_clk:
        // eori.w #4,d0; lea table,a0; move.b 3(a0,d0.l*4),cpu_clk.l
        guard let code = find([0x0A, 0x40, 0x00, 0x04, 0x41, 0xF9], below: window),
              code + 18 <= window,
              ram[code + 10..<code + 14].elementsEqual([0x13, 0xF0, 0x0C, 0x03]) else { return }
        let clock = ram[code + 14..<code + 18].reduce(0) { ($0 << 8) | Int($1) } - Int(NeXTBus.ramBase)
        // machine_slot[0]: is_cpu 1, cpu_type 6 (MC680x0), cpu_subtype 2 (68040), running 1.
        guard clock >= 0, clock < window,
              let slot = find([0, 0, 0, 1, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 0, 1], below: window),
              slot + 0x20 <= window else { return }
        let slotClock = slot + 0x1C..<slot + 0x20
        let (from, to) = (UInt8(board), UInt8(running))
        guard ram[clock] == from, ram[slotClock].elementsEqual([0, 0, 0, from]) else { return }
        ram[clock] = to
        ram[slot + 0x1F] = to
        boardClock = slot
    }

    private func find(_ needle: [UInt8], below end: Int) -> Int? {
        ram.withUnsafeBytes { buffer -> Int? in
            guard let origin = buffer.baseAddress,
                  let found = memmem(origin, end, needle, needle.count) else { return nil }
            return origin.distance(to: UnsafeRawPointer(found))
        }
    }
}
