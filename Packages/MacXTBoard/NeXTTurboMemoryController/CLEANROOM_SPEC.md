# NeXTTurboMemoryController — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTTurboMemoryController/` (library product
`NeXTTurboMemoryController`), the register bank of the NeXT turbo boards' memory controller
("TMC") at $02200000–$0220FFFF: system control register 1, a control register, the NMI
register, and the video interrupt and timing registers.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTTurboMemoryController/TMC.swift` (MacXT
HEAD 5defc07) and the package's test file. No NeXT manual for the TMC is held by the project;
modelled registers are those the ROM and NeXTSTEP read back. Policy choices are marked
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
| control | 16–19 | $0D17038F |
| NMI | 35 | 0 (only bit 0 is stored) |
| video control | 128 | 0 |
| horizontal timing | 136–139 | $31048118 |
| vertical timing | 140–143 | $10430340 |

Timing register layout (as composed by the original, field = value << shift): front porch
<< 25, sync << 19, back porch << 12, display count in bits 11..0.
- Horizontal: front porch $18, sync $20, back porch $48, display $118 (= 1120 / 4).
- Vertical: front porch $08, sync $08, back porch $30, display $340 (= 832).

### 3.2 System control register 1

Value = $0FFF0FDF OR
- cube (`station` false): $00008000 → $0FFF8FDF;
- monochrome station (`station` true, `color` false): $F0004000 → $FFFF4FDF;
- color station (`station` true, `color` true): $F0005000 → $FFFF5FDF.

Meaning per original comment: 33 MHz CPU, 100 ns memory, CPU type 8 (cube), 4 (monochrome
station) or 5 (color station), slot bits set on a station, every unused bit 1.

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
| 18 | control byte at offset 18 := value AND NOT $04 (no parity memory). |
| 16, 17, 19 | control byte at that offset := value. |
| 35 | NMI := value AND 1; if NMI = 1 set `nmiInterrupt`, else clear it. |
| 128 | video control := value AND NOT 1 (the pending bit is always cleared). If value bit 0 is set, clear `videoInterrupt`. Bit 1 enables the retrace interrupt, bit 2 the display (stored only). **[compat]** Writing with bit 0 clear clears the stored pending bit but leaves the interrupt line as it was. |
| 136–139 | horizontal timing byte := value. |
| 140–143 | vertical timing byte := value. |
| others (including 0–3) | ignored. |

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
| `tmcControlNMIAndRetraceInterrupt` | Control initial $0D17038F; parity bit stripped (writing $FF to 18 reads $FB); NMI raise/clear; retrace ignored until enabled; enabled retrace sets the line and pending bit (reads 3); writing bit 0 clears line and pending (reads 2); unmodelled offset reads 0. |

## Part 5 — Not modelled
Memory configuration effects of the control register, parity, the real video timing
generator, ADB (see NeXTADB), anything outside the offsets in 3.4.
