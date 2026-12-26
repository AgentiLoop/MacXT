# NeXTTurboMemoryController — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTTurboMemoryController/` (library product
`NeXTTurboMemoryController`), the register bank of the NeXT turbo boards' memory controller
("TMC") at $02200000–$0220FFFF: system control register 1, a control register, the NMI
register, and the video interrupt and timing registers.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTTurboMemoryController/TMC.swift` (MacXT
HEAD 5defc07) and the package's test file. No NeXT manual for the TMC is held by the project;
modelled registers are those NeXT's ROM and kernel use (3.2, Evidence). Policy choices are marked
**[compat]**.

Notation: bit 0 is least significant. Registers are 32-bit, big-endian: byte offset
`o` within a long holds bits (31 − 8·(o AND 3)) … (24 − 8·(o AND 3)).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTTurboMemoryController` and test target `NeXTTurboMemoryControllerTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice (not clean-room); records that the display size became an optional width/height pair. |
| `EXTRACTION.json`, `PROVENANCE.json` | 12 each | Identical; source/extracted SHA-256 hashes. |
| `Sources/NeXTTurboMemoryController/TMC.swift` | 95 | The `TMC` value type: identity word, control/NMI/video/timing registers, byte read/write, retrace interrupt, reset. |
| `Tests/NeXTTurboMemoryControllerTests/TMCTests.swift` | 49 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct TMC` | One controller. |
| `public static let videoInterrupt: UInt32 = 0x0000_2000` | Board interrupt-status bit for the retrace interrupt. |
| `public static let nmiInterrupt: UInt32 = 0x8000_0000` | Board interrupt-status bit for the NMI. |
| `public let systemControl1: UInt32` | Identity word (3.2), fixed at construction. |
| `public var displaySize: (width: Int, height: Int)?` | Guest screen size override (3.5). nil = the boards' own 1120 × 832 timing. Settable at any time; survives `reset()`. |
| `public init(station: Bool, color: Bool)` | 3.2; all other registers at their initial values (3.1). `displaySize` nil. |
| `public static func register(_ address: UInt32) -> UInt32?` | 3.3. |
| `public func readByte(_ offset: UInt32) -> UInt8` | 3.4. No side effects. |
| `public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32)` | 3.6. |
| `public mutating func videoRetrace(interrupts: inout UInt32)` | 3.7. |
| `public mutating func reset()` | 3.8. |

`interrupts` is the board interrupt-status word; only the bits named above are changed.

---

## Part 3 — Detailed behaviour (TMC.swift)

### 3.1 State and initial values

| Register | Offset(s) | Initial |
|---|---|---|
| system control 1 | 0–3 | see 3.2 (read-only) |
| control | 16–19 | 0 |
| NMI | 35 | 0 (only bit 0 is stored) |
| video control | 128 | 0 |
| horizontal timing | 136–139 | $00000118 (1120 / 4) |
| vertical timing | 140–143 | $00000340 (832) |

The low twelve bits of the two timing registers are the display's columns in fours and its
rows; the rest of each register is 0 until written.

### 3.2 System control register 1

Value = $00000017 OR
- cube (`station` false): $00008000;
- monochrome station (`station` true, `color` false): $00004000;
- color station (`station` true, `color` true): $00005000.

#### Evidence

No manual for the TMC is held. These values were settled on MacXT itself (December 2026) with
ROM 3.3 v74 starting NeXTSTEP 3.3 and OPENSTEP 4.2 on the NeXTcube Turbo and the NeXTstation
Turbo Color, 600 million instructions each, comparing the registers and the picture at the end:

- The ROM reads system control 1 first and then writes all four bytes of the control register
  ($0DF4838B) before it ever reads it. Nothing was seen to read the value the register has
  before that, and with 0 there, at power-on and after a reset, the runs end the same.
- The timing registers: the Rev 3.3 ROM writes both when it starts on the NeXTcube Turbo ($0100039A:
  $6302F118 and $00438340) and has values for the NeXTstation Turbo Color ($0100C68A: $29044118 and
  $021A0340). (An earlier edition said that nothing writes them.) The low twelve bits of all four are
  $118 = 1120 / 4 and $340 = 832, and NEXTSTEP 3.3's kernel takes just those bits, the first times
  four, for the screen's size ($04097F02). The bits above are 0 here until written.
- The NMI register: the kernel's `_adb_force_NMI` and the ROM ($0100C5C6) set bit 0 of the long at $02200020;
  the kernel's `_nmi` and the ROM ($01009FFC) test the bit and take it back by writing 0.
- System control 1, one bit inverted a run (NeXTSTEP 3.3): bits 0-2, 4-5 and 12-15 change the run, the other
  23 do not and are 0. The values kept in the nine bits that matter (7 in bits 2-0, 1 in bits
  5-4, the board code in bits 15-12) are the ones the boards have always started with here;
  what each code means to the ROM has not been worked out. The monochrome station's code was
  not run: MacXT builds no such board.
- Since then (December 2026, with the board registers) NeXT's own names for the fields were
  found: the Rev 3.3 ROM's monitor holds a table for this register, which its `s` command
  shows as `scr1` on a turbo board (it reads $02200000 when bits 15:12 of the long at
  $0200C000 are 4). The fields: "sid" bits 31:28, "machine" 15:12, "rev" 11:8, "vmss" 7:6,
  "mmss" 5:4, "cspd" 2:0. The monitor shows `00008017<sid=0,machine=8,rev=0,vmss=0,mmss=1,
  cspd=7>` on the NeXTcube Turbo and `00005017<…machine=5…>` on the NeXTstation Turbo Color,
  and the ROM's banner for these values is "CPU MC68040 33 MHz, memory 70 nS". The machine
  numbers are those of NetBSD's `next68k/nextrom.h` (`NeXT_CUBE_TURBO` 8, `NeXT_TURBO_COLOR`
  5, `NeXT_TURBO_MONO` 4). So the nine bits that matter are the machine, the memory speed
  and the clock speed, and the board codes kept here are NeXT's machine types.

### 3.3 Address decode

`register(address)` returns `address AND $FFFF` when `address >> 16 == $0220` and
`address AND $FF00 ≠ $8000`; otherwise nil. The excluded page $02208000–$022080FF belongs to
the ADB controller (separate package).

### 3.4 readByte(offset)

| Offset | Returns |
|---|---|
| 0–3 | big-endian byte of system control 1 |
| 16–19 | big-endian byte of control |
| 35 | NMI register |
| 128 | video control |
| 136–139 | big-endian byte of the effective horizontal timing (3.5) |
| 140–143 | big-endian byte of the effective vertical timing (3.5) |
| anything else | 0 |

### 3.5 Effective timing (display-size override)

When `displaySize` is set, reads of the timing registers return the stored value with its
low 12 bits replaced by:
- horizontal: width / 4 (integer division);
- vertical: height.
The replacement value is OR-ed in unmasked, so a value above $FFF would spill into bit 12
and up. **[compat]** The stored timing is never changed by the override, and whatever the
guest writes, the override is what reads back. NeXTSTEP 3.3 and OPENSTEP 4.2 take the turbo
screen size from these display counts.

### 3.6 writeByte(value, offset, interrupts)

| Offset | Effect |
|---|---|
| 16–19 | control byte at that offset := value; then bit 10 of the register (byte 18, $04) is cleared: the parity check bit is not held (evidence below). |
| 35 | NMI := value AND 1; if NMI = 1 set `nmiInterrupt`, else clear it. |
| 128 | video control := value AND NOT 1. Bit 1 enables the retrace interrupt, bit 2 the display (stored only). If value bit 0 is set, a standing retrace interrupt is taken back: bit 0 reads 0 and `videoInterrupt` is cleared. If it is clear, a standing interrupt stays: bit 0 reads 1 and the line is left set **[assumed; evidence below]**. |
| 136–139 | horizontal timing byte := value. |
| 140–143 | vertical timing byte := value. |
| others (including 0–3) | ignored. |

#### Evidence

The Rev 3.3 v74 ROM, disassembled, and starts of NeXTSTEP 3.3 and OPENSTEP 4.2 on the
NeXTcube Turbo and the NeXTstation Turbo Color (December 22, 2026; 600 million instructions
each, every access to these registers traced, the registers and the picture compared at the
end):

- **Bit 10 of the control register.** The ROM's memory sizing calls $01003EE8 for a bank
  ($01003806). The routine sets bit 10 (`oril #$400,$02200010`), writes and reads patterns
  in the bank, and returns the register AND $400, clearing the bit. A bank for which the bit
  was still set gets $08 in its descriptor byte; when some banks have it and others do not,
  the ROM can print ($01003848) "All of the SIMMs must be parity SIMMs if you want parity
  to work." For the call the ROM installs a vector table ($01003FF2) whose vector 31
  (level 7) is $01003FA2: that routine writes 0 to $02200004, clears bit 10 and returns.
  So the bit is clear after the call when the level 7 interrupt came during it and set
  when it did not. With the bit held as written, all four runs end with other registers, and
  the NeXTstation Turbo Color's ROM puts lines on the screen that read "…of page mode SIMMs
  but have … of parity page mode…": it takes the banks for parity SIMMs, against its
  configuration memory. MacXT's boards have no parity SIMMs and do not model the level 7
  interrupt of a parity error, so the bit is not held: what the ROM reads after its own
  routine has run.
- **The video register.** In the four runs nothing reads $02200080. It is written with 4
  and with 6 only while no interrupt stands, and with 5 while one stands (then 6). A write
  with bit 0 clear while an interrupt stands was not seen, so what it does to the hardware
  is not known. Bit 0 and the interrupt line are one state here; an earlier model cleared
  the bit and left the line on such a write, and the four runs end the same with either.

### 3.7 videoRetrace(interrupts)

If video control bit 1 is clear: nothing. Otherwise set video control bit 0 (pending) and
set `videoInterrupt`.

### 3.8 reset()

All registers return to 3.1's initial values; `systemControl1` and `displaySize` are kept.
`interrupts` is not touched (the method has no such parameter).

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `tmcIdentityForEachTurboBoard` | The three identity words; decode of $02200010 → $10; ADB page and $02210000 undecoded. |
| `tmcDisplayCountsFollowTheChosenSizeWhateverIsWritten` | Default counts 280 and 832; override 1920 × 1080 reads 480 and 1080; a guest write does not change the override; override survives reset. |
| `tmcControlNMIAndRetraceInterrupt` | Control initial 0; parity bit stripped (writing $FF to 18 reads $FB); NMI raise/clear; retrace ignored until enabled; enabled retrace sets the line and pending bit (reads 3); writing bit 0 clears line and pending (reads 2); unmodelled offset reads 0. |

## Part 5 — Not modelled
Memory configuration effects of the control register, parity, the real video timing
generator, ADB (see NeXTADB), anything outside the offsets in 3.4.
