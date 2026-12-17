# MC68HC68T1 — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/MC68HC68T1Clock/` (library product `MC68HC68T1Clock`), the
Motorola MC68HC68T1 real-time clock with 32 bytes of RAM as wired to a NeXT board's SCR2
serial pins, bit-serial at the interface level.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/MC68HC68T1Clock/RTCSerial.swift` (MacXT HEAD
b59304c) and the package's test file. Register map, burst wrap and BCD encoding are from
Motorola's data sheet MC68HC68T1/D (Table 1 p. 10, serial protocol p. 18); NeXT's wiring and
RAM contents are what the ROM and NeXTSTEP read back. Policy choices are marked **[compat]**.

Notation: bit 0 is least significant. BCD(n) = ((n / 10) mod 10) << 4 | (n mod 10).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `MC68HC68T1Clock` and test target `MC68HC68T1ClockTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice (not clean-room). |
| `EXTRACTION.json`, `PROVENANCE.json` | — | Source/extracted hashes. |
| `Sources/MC68HC68T1Clock/RTCSerial.swift` | 243 | The `RTCSerial` value type: cold-start RAM image, serial shift state machine, register/RAM map, host-time clock with guest offset, BCD/12-hour encoding, calendar conversion. Imports Foundation (for the host clock only). |
| `Tests/MC68HC68T1ClockTests/RTCSerialTests.swift` | 226 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct RTCSerial` | One chip. |
| `public init(rom: [UInt8]? = nil, color: Bool = false, turbo: Bool = false)` | 3.2. |
| `public var verboseBoot: Bool` | Read/write boot selection; mandatory additive contract below. |
| `public var seconds: Int` | Get: the override if one was assigned, else host UTC seconds since 1970 (truncated). Set: installs a deterministic override. |

### Boot-mode extension (post-baseline, mandatory for Clean Room I)

This additive contract preserves verbose and graphical boot beyond the historical evidence
revision above. It does not require changing the package manifest or existing tests.

The `verboseBoot` getter returns whether RAM byte 14 (address $0E) has bit $08 set.
The setter changes only that bit: true sets it (verbose), false clears it (graphical).
Preserve all other bits and payload bytes; recompute the checksum on every assignment,
including assignment of the current value. Sum bytes 0–29 as fifteen big-endian 16-bit
words, fold end-around carries until the result fits 16 bits, complement it, and store
high/low bytes at 30/31. The folded sum of all 32 bytes as words is then $FFFF.
Evidence: `Sources/MC68HC68T1Clock/RTCSerial.swift:42–56`.

ROM-backed initialization keeps byte 14 = $0B and starts verbose. With the other bits
unchanged, graphical gives $03 and verbose gives $0B. No-ROM initialization remains
all-zero RAM (getter false). Both `reset()` and `resetInterface()` preserve the mode and
RAM. Guest serial RAM writes do not automatically repair the checksum; they must not be
routed through the host boot-mode setter.
Evidence: `Sources/MC68HC68T1Clock/RTCSerial.swift:15,29–56,125–135,150–163`.

Application integration is also mandatory: the root `CLEANROOM_SPEC.md` boot-mode addendum
specifies the Boot menu, next-Start/not-Reset behavior, bus forwarding, and backward-compatible
last-session/named-machine persistence. Root `Tests/MacXTTests/BootModeTests.swift:8–67`
pins NVRAM preservation/checksum, persistence/legacy defaults, and reset survival for every
machine type. Its opt-in real-boot cases (lines 69–109) require `MACXT_BOOT_MODE_HD` and
`MACXT_BOOT_MODE_ROM`, use a temporary disk copy, and require OCR `File Viewer` in both
modes within 240 seconds and two billion instructions; skipped cases are not boot evidence.
Optional Turbo, wide-screen and PV SSD inputs are specified in the root addendum.

### Remaining public members

| Member | Behaviour |
|---|---|
| `public mutating func advanceSecond()` | If an override exists, add 1 to it; otherwise nothing. |
| `public enum Unsupported: Error, Equatable, CustomStringConvertible` | `command(UInt8)` — description "Unimplemented RTC command: 0x" + lowercase hex without padding; `powerDown` — "RTC power down requested". |
| `public mutating func reset()` | 3.4. |
| `public mutating func resetInterface()` | 3.4. |
| `public mutating func startInterface()` | 3.4. |
| `public mutating func exchange(_ input: Bool) throws -> Bool` | One serial clock (3.5). Returns the output (MISO) bit. |

Consumer contract (MacXT board): SCR2 drives chip-enable and the clock; on chip-enable
rising it calls `startInterface()`, on deselect `resetInterface()`, and calls `exchange` once
per falling clock edge with the data-out bit, latching the returned bit into SCR2.

---

## Part 3 — Detailed behaviour (RTCSerial.swift)

### 3.1 State

| Item | Initial |
|---|---|
| RAM | 32 bytes, zero (or cold-start image 3.2) |
| time registers T0…T6 | 7 bytes zero: seconds, minutes, hours, day of week, date, month, year |
| status | 0 |
| clock control | $80 (START set) |
| interrupt control | 0 |
| offset | 0 seconds |
| override | none |
| transfer state | address phase, 8 bits remaining, shift register 0 |

Note: `init` does not latch the time; time registers read 0 until `reset()` or
`startInterface()` latches. **[compat]**

### 3.2 Cold-start RAM (when `rom` is supplied)

Requires `rom.count ≥ 14` (precondition failure otherwise). Bytes not listed are 0.

| RAM byte | Value |
|---|---|
| 0 | $94 (reset signature 9, allow eject) |
| 1 | $0F |
| 2 | $40 (brightness, volume zero) |
| 4–9 | rom[8…13] (copied) |
| 10 | turbo: $02; else color: $F2; else $FB |
| 11 | turbo or color: $49; else $6D (parity flags + four 3-bit SIMM codes) |
| 14 | $0B (power-on, extended SCSI, verbose tests; no loop) |
| 17 | turbo: $A0; else $20 (console slot 0; new-clock-chip bit on turbo) |
| 18, 19 | $73, $64 ("sd" boot device; then NULs) |
| 30, 31 | checksum (below) |

Checksum: sum = 0; for i = 0, 2, …, 28: sum += (RAM[i] << 8 | RAM[i+1]); then fold
sum := (sum AND $FFFF) + (sum >> 16) after each addition. Checksum = NOT sum, low 16 bits;
RAM[30] = high byte, RAM[31] = low byte.

### 3.3 Address map (7-bit address after the command byte)

| Address | Read | Write |
|---|---|---|
| $00–$1F | RAM byte | RAM byte |
| $20–$26 | T0–T6 | T(n) := value AND mask; masks [$FF, $FF, $BF, $07, $FF, $FF, $FF]; then if clock control has START, set the time (3.7). |
| $30 | status AND $5F; then status := status AND $04 | ignored |
| $31 | clock control | 3.6 |
| $32 | interrupt control | interrupt control := value; if value bit 6 set, throw `powerDown` (after storing). |
| everything else (incl. alarm $28–$2A, $60–$7F) | 0 | ignored |

Status is never set by anything in the model, so reads return 0.

Burst next address: $1F → $00; $32 → $20; otherwise +1 (wrapping at 8 bits).

### 3.4 Interface control

- `resetInterface()`: address phase, 8 bits remaining, shift 0. A partially shifted write
  byte is discarded.
- `startInterface()`: if clock control has START, latch the time (3.8). Otherwise nothing.
- `reset()`: clock control := $80; latch the time; resetInterface. RAM, interrupt control,
  status and the offset are kept.

### 3.5 exchange(input) — bits are MSB first

**Address phase:** next := (shift << 1) | input.
- If this is the 8th bit (remaining = 1) and (next AND $60) = $40, throw
  `command(next)` without changing state. (Commands $40–$5F and $C0–$DF — the extended RAM
  this chip lacks.) **[compat]**
- shift := next; remaining −= 1. When remaining reaches 0: bit 7 clear → read transaction at
  address (next AND $7F); bit 7 set → write transaction at (next AND $7F); remaining := 8;
  shift := 0.
- Returns `input`.

**Read transaction:** if remaining = 8, shift := read(address) (3.3, with side effects).
Output := shift bit 7; shift <<= 1; remaining −= 1. At 0: next address, remaining := 8.
Returns the output bit. The input bit is ignored.

**Write transaction:** shift := (shift << 1) | input; remaining −= 1. At 0: write(shift, to
address) (may throw; on throw the state stays at this address with remaining 0 — **[compat]**),
then next address, remaining := 8, shift := 0. Returns `input`.

The direction is fixed for the whole transaction, across burst wraps.

### 3.6 Clock control write ($31)

started := value has START ($80) and the old value lacked it. clock control := value. If
started, set the time (3.7). Clearing START freezes the time registers at their last latched
or written values (no latching while stopped).

### 3.7 Set time (guest write)

Interpret the registers: year = 1900 + dec(T6) where dec(b) = (b >> 4) × 10 + (b AND $F)
(so $C6 → 2026); month = dec(T5); day = dec(T4); hour = hour value (3.9); minute = dec(T1);
second = dec(T0). Compute days since 1970-01-01 in the proleptic Gregorian calendar (no
validation of fields), total = days × 86400 + hour × 3600 + minute × 60 + second.
offset := total − `seconds` (current host or override value). The day-of-week register is
not used.

### 3.8 Latch time

s = `seconds` + offset. dayCount = floor(s / 86400); secondOfDay = s − dayCount × 86400.
Convert dayCount to (year, month, day) in the proleptic Gregorian calendar (inverse of 3.7).
weekday = ((dayCount mod 7, truncated toward zero) + 7 + 4) mod 7, Sunday = 0
(1970-01-01 was Thursday).
Registers: T0 = BCD(second), T1 = BCD(minute), T2 = hour encoding (3.9), T3 = BCD(weekday
+ 1) (Sunday = 1), T4 = BCD(day), T5 = BCD(month), T6 = year encoding: tens nibble =
((year − 1900) / 10) AND $F, units = (year − 1900) mod 10 — the decade carries past 99
(2026 → $C6). **[compat]**

### 3.9 Hours

Mode is T2 bit 7 as currently stored (1 = 12-hour).
- Encode hour h (0–23): 24-hour → BCD(h). 12-hour → $80 | ((h / 12) << 5) |
  BCD(((h + 11) mod 12) + 1). Midnight = $92, noon = $B2, 1 PM = $A1.
- Decode: 24-hour → dec(T2). 12-hour → (dec(T2 AND $1F) mod 12) + bit 5 × 12.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `rtcRAMAllAddressesAndValues` | Every RAM address stores every value. |
| `rtcBurstWrapsAndRejectsMissingRAM` | RAM burst wraps $1F → $00 in both directions; every command with bits 6..5 = 10 throws. |
| `rtcClockReadsHostTimeAndAcceptsWrites` | Fixed time 2026-12-03 13:30:45 reads $45 $30 $13 $05 $03 $12 $C6; status 0, control $80, interrupt control 0, wrap $32 → $20; a written 1988 date advances with host seconds; 12-hour mode 1 PM = $A1; power-down bit throws. |
| `rtcEveryHourEncodingAndWrite` | All 24 hours in both modes, written then advanced over 25 hours, including day rollover. |
| `rtcClockBurstWriteKeepsDirectionAcrossWrap` | A write burst from $31 wraps through $32 to $20/$21 and stays a write. |
| `rtcResetPreservesYear` | Years 1969–3001 latch identically across repeated resets, year encoding as 3.8. |
| `rtcUsesLiveHostClock` | Without override, latches the live host time; `advanceSecond` does nothing; `seconds` tracks the host. |
| `rtcGuestOffsetSurvivesResetAndLatches` | Guest date offset survives `reset()`; time is frozen while the interface is active and re-latched on reset. |
| `rtcPartialWritesAreDiscarded` | 0–7 bits of an interrupted byte change nothing. |

## Part 5 — Not modelled
Interrupt pin, alarm (writes ignored), periodic interrupt, watchdog, power sense, power-down,
the clock-out pin, the turbo board's MCCS1850 clock chip.
