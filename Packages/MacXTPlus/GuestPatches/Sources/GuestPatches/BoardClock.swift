// The board speed a running NeXTSTEP 3.3 or OPENSTEP 4.2 kernel reports, changed in guest
// memory to the speed MacXT runs. Written from this module's CLEANROOM_SPEC.md (Part 3).
// Manual: none for the patch, which is MacXT's own. `machine_slot[0]` is Mach's
//   `struct machine_slot` (<mach/machine.h>: is_cpu, cpu_type, cpu_subtype, running, three
//   cpu_ticks, clock_freq at offset $1C); the instruction bytes searched for are facts of the two
//   kernels (CLEANROOM_SPEC.md 3.2).

import Foundation

/// MacXT runs the boards at 50 MHz, or 66 MHz on Turbo boards, but the NeXTSTEP 3.3 and
/// OPENSTEP 4.2 kernels read the speed code of a 25 MHz or 33 MHz board. Once `m68k_init`
/// has stored that speed in `cpu_clk` and in `machine_slot[0]`'s clock, both are rewritten
/// in RAM, so hostinfo and the Workspace report the speed MacXT runs. Nothing on disk is
/// written.
public enum BoardClock {
    /// What to store in main memory.
    public struct Change: Equatable {
        /// Offset in RAM of `machine_slot[0]`: hand it back as `reported` next time.
        public let slot: Int
        /// Offsets in RAM of the two bytes that hold the speed: `cpu_clk` and the low byte of
        /// `machine_slot[0]`'s clock.
        public let bytes: [Int]
        public let megahertz: UInt8
    }

    /// Kernels are looked for in the first 2 MiB of main memory.
    static let window = 0x20_0000

    /// The change that makes the kernel in `ram` report `running` MHz instead of the real
    /// board's `board` MHz; nil when there is no kernel yet, when it has not stored the board's
    /// speed yet, or when the slot at `reported` already holds `running`. Reads only.
    public static func change(in ram: UnsafeRawBufferPointer, ramBase: UInt32, board: Int, running: Int,
                              reported: Int?) -> Change? {
        let window = min(ram.count, Self.window)
        let to = UInt8(running)
        func holds(_ bytes: [UInt8], at offset: Int) -> Bool {
            bytes.indices.allSatisfy { ram[offset + $0] == bytes[$0] }
        }
        func find(_ needle: [UInt8]) -> Int? {
            guard let origin = ram.baseAddress, window >= needle.count else { return nil }
            // memmem keys on the needle's first byte, and a zero first byte matches nearly all
            // of a mostly blank memory: key on the first nonzero byte instead (memchr), and
            // compare the whole needle at each candidate. Candidates come in address order, so
            // the first match is memmem's.
            guard let anchorIndex = needle.firstIndex(where: { $0 != 0 }) else {
                return memmem(origin, window, needle, needle.count).map { origin.distance(to: UnsafeRawPointer($0)) }
            }
            let anchorByte = Int32(needle[anchorIndex])
            let lastAnchor = window - needle.count + anchorIndex
            var searchFrom = anchorIndex
            while searchFrom <= lastAnchor,
                  let anchorHit = memchr(origin + searchFrom, anchorByte, lastAnchor - searchFrom + 1) {
                let start = origin.distance(to: UnsafeRawPointer(anchorHit)) - anchorIndex
                if memcmp(origin + start, needle, needle.count) == 0 { return start }
                searchFrom = start + anchorIndex + 1
            }
            return nil
        }
        if let slot = reported, slot + 0x20 <= window, holds([0, 0, 0, to], at: slot + 0x1C) { return nil }
        // m68k_init's turbo branch, present in every kernel, names cpu_clk:
        // eori.w #4,d0; lea table,a0; move.b 3(a0,d0.l*4),cpu_clk.l
        guard let code = find([0x0A, 0x40, 0x00, 0x04, 0x41, 0xF9]),
              code + 18 <= window,
              holds([0x13, 0xF0, 0x0C, 0x03], at: code + 10) else { return nil }
        let clock = (0..<4).reduce(0) { ($0 << 8) | Int(ram[code + 14 + $1]) } - Int(ramBase)
        // machine_slot[0]: is_cpu 1, cpu_type 6 (MC680x0), cpu_subtype 2 (68040), running 1.
        guard clock >= 0, clock < window,
              let slot = find([0, 0, 0, 1, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 0, 1]),
              slot + 0x20 <= window else { return nil }
        let from = UInt8(board)
        guard ram[clock] == from, holds([0, 0, 0, from], at: slot + 0x1C) else { return nil }
        return Change(slot: slot, bytes: [clock, slot + 0x1F], megahertz: to)
    }
}
