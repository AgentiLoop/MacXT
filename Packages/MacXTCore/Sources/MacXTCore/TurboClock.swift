import Foundation

extension NeXTBus {
    /// The turbo board runs at a 50 MHz equivalent, but the NeXTSTEP 3.3 and OPENSTEP 4.2
    /// kernels read the speed code of a 33 MHz board. Once `m68k_init` has stored 33 in
    /// `cpu_clk` and in `machine_slot[0]`'s clock, both are rewritten to 50 in RAM, so
    /// hostinfo and the Workspace report 50 MHz. Nothing on disk is written. Answers true
    /// when the loaded kernel reports 50.
    mutating func reportTurboClock() -> Bool {
        let window = min(ram.count, 0x20_0000)
        // m68k_init, turbo branch: eori.w #4,d0; lea table,a0; move.b 3(a0,d0.l*4),cpu_clk.l
        guard let code = find([0x0A, 0x40, 0x00, 0x04, 0x41, 0xF9], below: window),
              code + 18 <= window,
              ram[code + 10..<code + 14].elementsEqual([0x13, 0xF0, 0x0C, 0x03]) else { return false }
        let clock = ram[code + 14..<code + 18].reduce(0) { ($0 << 8) | Int($1) } - Int(NeXTBus.ramBase)
        // machine_slot[0]: is_cpu 1, cpu_type 6 (MC680x0), cpu_subtype 2 (68040), running 1.
        guard clock >= 0, clock < window,
              let slot = find([0, 0, 0, 1, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 0, 1], below: window),
              slot + 0x20 <= window else { return false }
        let slotClock = slot + 0x1C..<slot + 0x20
        if ram[clock] == 50, ram[slotClock].elementsEqual([0, 0, 0, 50]) { return true }
        guard ram[clock] == 33, ram[slotClock].elementsEqual([0, 0, 0, 33]) else { return false }
        ram[clock] = 50
        ram[slot + 0x1F] = 50
        return true
    }

    private func find(_ needle: [UInt8], below end: Int) -> Int? {
        ram.withUnsafeBytes { buffer -> Int? in
            guard let origin = buffer.baseAddress,
                  let found = memmem(origin, end, needle, needle.count) else { return nil }
            return origin.distance(to: UnsafeRawPointer(found))
        }
    }
}
