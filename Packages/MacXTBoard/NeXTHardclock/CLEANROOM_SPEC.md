# NeXTHardclock — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTHardclock/` (library product `NeXTHardclock`),
the NeXT 68030/68040 board's 16-bit microsecond periodic timer ("hardclock").
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTHardclock/Hardclock.swift` (MacXT HEAD
5defc07) and the package's test file. No NeXT hardware manual for this timer is held by the
project; behaviour is what NeXTSTEP's clock driver and the ROM power-on test rely on. Choices
that are policy rather than documented hardware are marked **[compat]** and must be
reproduced for a drop-in replacement for the consumer (MacXT `BoardRegisters`).

Notation: bit 0 is least significant. Time `now` is a `UInt64` count of microseconds
supplied by the consumer, monotonically non-decreasing.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTHardclock` and test target `NeXTHardclockTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice (not clean-room). |
| `EXTRACTION.json`, `PROVENANCE.json` | 12 each | Identical; source/extracted SHA-256 hashes. |
| `Sources/NeXTHardclock/Hardclock.swift` | 85 | The `Hardclock` value type: address decode, latch/counter/CSR, read/write, deadline scheduling. |
| `Tests/NeXTHardclockTests/HardclockTests.swift` | 44 | Swift Testing; see Part 4. |

Architecture note: the timer is passive. It never reads a clock itself; every method that
depends on time takes `now`. It exposes the next expiry time (`deadline`) so the consumer can
schedule a call to `advance(now:interrupts:)`.

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct Hardclock` | One timer. |
| `public static let interrupt: UInt32 = 0x2000_0000` | The timer's bit (bit 29) in the board's interrupt-status word. |
| `public private(set) var deadline: UInt64?` | Absolute time at which the count runs out while the timer runs; `nil` when not scheduled. |
| `public init()` | CSR 0, latch 0, counter $FFFF, last-time 0, deadline nil. |
| `public mutating func reset()` | 3.4. |
| `public static func register(_ address: UInt32) -> Int?` | 3.2. |
| `public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8` | 3.5. |
| `public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32)` | 3.6. |
| `public mutating func advance(now: UInt64, interrupts: inout UInt32)` | 3.7. |

`interrupts` is the consumer's interrupt-status word; the timer only sets or clears its own
bit and leaves all other bits unchanged.

---

## Part 3 — Detailed behaviour (Hardclock.swift)

### 3.1 State and constants

| Item | Width | Meaning |
|---|---|---|
| CSR | 8 bits | Bit 7 ($80) ENABLE, bit 6 ($40) LOAD (never stored, see 3.6). Other bits stored as written. |
| latch | 16 bits | Reload value. Register 0 = high byte, register 1 = low byte. |
| counter | 16 bits | Count at the start of the current period (not decremented continuously). |
| last time | 64 bits | Time at which the current period started. |
| deadline | optional 64 bits | See Part 2. |

### 3.2 Address decode

`register(address)`:
- If address is outside [$02016000, $02018000): nil.
- Else r = address AND 7. Return r if r ∈ {0, 1, 4}; otherwise nil.
So the block of three registers repeats every 8 bytes across the 8 KiB window (e.g.
$02017FF8 decodes as register 0).

### 3.3 Remaining count

remaining(now):
- If ENABLE is clear, or counter = 0: return counter.
- Else elapsed = now − last time. If elapsed > counter return 0, else return
  counter − elapsed.

Reads never modify any state (**[compat]**: the original hardware is believed to subtract
elapsed time on every read so repeated reads count down twice; this model deliberately does
not).

### 3.4 reset()

CSR := 0, counter := $FFFF, deadline := nil. The latch and last time keep their values. The
interrupt bit is not touched.

### 3.5 readByte(register, now, interrupts)

- Register 0: high byte of remaining(now).
- Register 1: low byte of remaining(now).
- Any other register value (normally 4, the CSR): clear `interrupt` in `interrupts`, return
  the stored CSR (LOAD always reads 0).

### 3.6 writeByte(value, register, now, interrupts)

- Register 0: latch high byte := value.
- Register 1: latch low byte := value.
- Any other register (CSR), in this exact order:
  1. changed := old CSR XOR value.
  2. left := remaining(now) computed with the OLD CSR.
  3. CSR := value.
  4. If value has LOAD: counter := latch.
  5. If value has ENABLE and (value has LOAD or ENABLE changed):
     - if counter ≠ 0: last time := now; deadline := now + counter.
     - if counter = 0: nothing else (deadline keeps whatever value it had). **[compat]**
  6. Else if value lacks ENABLE and ENABLE changed (i.e. the timer is being stopped):
     counter := left; deadline := nil. (If LOAD was also set, `left` overwrites the latch
     value loaded in step 4.) **[compat]**
  7. Clear LOAD in the stored CSR.
  8. Clear `interrupt` in `interrupts`.

Writing ENABLE again while already enabled and without LOAD does not restart the period.

### 3.7 advance(now, interrupts)

If deadline is nil or now < deadline: do nothing. Otherwise:
1. Set `interrupt` in `interrupts`.
2. counter := latch.
3. last time := the old deadline (not `now`) — periods do not drift.
4. deadline := old deadline + counter if counter ≠ 0, else nil.

Only one period is processed per call; if `now` is several periods late, the new deadline may
already be ≤ now and the next call fires again.

### 3.8 Consumer usage (MacXT)
The board reads/writes bytes through `register(_:)`, passes its microsecond clock as `now`,
includes `deadline` when computing its next event, and calls `advance` at each event.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `hardclockDecodesItsRegistersEveryEightBytes` | Registers 0, 1, 4 decode; 2 does not; repetition to $02017FF8; nil at $02018000 and $02015FFF. |
| `hardclockCountsDownInterruptsAndReloads` | Latch $0010, enable+load at t=100 gives deadline 116; reads at 104 return 0 and 12 and do not change the count; advance at 115 does nothing, at 116 raises the interrupt and schedules 132; CSR reads $80 (LOAD not stored) and the read releases the interrupt. |
| `hardclockDisableKeepsRemainingCountAndResetKeepsLatch` | Disabling at t=4 freezes 12 remaining and clears the deadline; reset gives $FFFF; re-enabling after reset reloads from the surviving latch (deadline 76 at t=60). |

## Part 5 — Not modelled
Any CSR bits other than ENABLE and LOAD, sub-microsecond resolution, bus timing.
