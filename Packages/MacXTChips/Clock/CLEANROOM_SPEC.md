# MC68HC68T1 — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/MC68HC68T1Clock/` (library product `MC68HC68T1Clock`), the
Motorola MC68HC68T1 real-time clock with 32 bytes of RAM as wired to a NeXT board's SCR2
serial pins, bit-serial at the interface level.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the chip (3.1, 3.3 to 3.9) was derived by reading
`Sources/MC68HC68T1Clock/RTCSerial.swift` (MacXT HEAD b59304c) and the package's test file;
register map, burst wrap and BCD encoding are from Motorola's data sheet MC68HC68T1/D (Table 1
p. 10, serial protocol p. 18). Policy choices are marked **[compat]**. The data sheet itself is
held since 24 December 2026; `CLEANROOM_II.md`, 2.1, has the chip's rules read against it.

What NeXT's ROM keeps in the chip's RAM, and the bytes a machine starts with (3.2), were
re-derived in December 2026 from NeXT's own material and from measurement; Part 5 has the
evidence, and each rule of 3.2 says what it rests on.

Notation: bit 0 is least significant. BCD(n) = ((n / 10) mod 10) << 4 | (n mod 10).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `MC68HC68T1Clock` and test target `MC68HC68T1ClockTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 5 | Where the two source files come from (neither is clean-room). |
| `EXTRACTION.json`, `PROVENANCE.json` | — | Source/extracted hashes. |
| `Sources/MC68HC68T1Clock/RTCSerial.swift` | 159 | The `RTCSerial` value type: the chip's registers and the transfers that reach them. |
| `Sources/MC68HC68T1Clock/SerialTransfer.swift` | 29 | `IncomingByte`, `OutgoingByte`: the bits of a byte on the line. |
| `Sources/MC68HC68T1Clock/ClockFace.swift` | 112 | `ClockFace`, the seven time registers and the instant they show; `CalendarDay`. |
| `Sources/MC68HC68T1Clock/TimeSource.swift` | 45 | `TimeSource`: the Mac's clock, or a time that was set. Imports Foundation. |
| `Sources/MC68HC68T1Clock/NVRAM.swift` | 122 | `ParameterRAM`, what NeXT's ROM keeps in the RAM, its checksum and the bytes a machine starts with (3.2); `RTCSerial`'s boot settings. |
| `Tests/MC68HC68T1ClockTests/RTCSerialTests.swift`, `LatchTests.swift` | 240, 109 | Swift Testing; see Part 4. |
| `Tests/MC68HC68T1ClockTests/NVRAMTests.swift` | 88 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct RTCSerial` | One chip. |
| `public init()` | A chip whose RAM is 32 zero bytes. |
| `public init(memoryCode: UInt16)` | A chip whose RAM holds the start image of 3.2. |
| `public var clockRAM: [UInt8]` | Get: the 32 RAM bytes as they stand. Set: exactly 32 bytes replace them as given (no checksum is made); any other count is ignored. |
| `public var verboseBoot: Bool`, `bootDrive: String`, `bootCommand: String` | The boot settings of 3.2. |
| `public var seconds: Int` | Get: the override if one was assigned, else host UTC seconds since 1970 (truncated). Set: installs a deterministic override. |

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
| RAM | 32 bytes, zero (or the start image 3.2) |
| time registers T0…T6 | 7 bytes zero: seconds, minutes, hours, day of week, date, month, year |
| status | 0 |
| clock control | $80 (START set) |
| interrupt control | 0 |
| offset | 0 seconds |
| override | none |
| transfer state | address phase, 8 bits remaining, shift register 0 |

Note: `init` does not latch the time; time registers read 0 until `reset()` or
`startInterface()` latches. **[compat]**

### 3.2 What the ROM keeps in the RAM

The chip knows nothing of this: to it the 32 bytes are RAM. NeXT's ROM and systems keep the
machine's settings there, as NeXT's `struct nvram_info` lays them out (5.1). The bytes this
module reads or writes:

| RAM byte | Field | What it is |
|---|---|---|
| 0–3 | `ni_reset` (4 bits), `ni_alt_cons`, `ni_allow_eject`, `ni_vol_r` (6), `ni_brightness` (6), `ni_hw_pwd` (4), `ni_vol_l` (6), `ni_spkren`, `ni_lowpass`, `ni_boot_any`, `ni_any_cmd` | most significant bit first |
| 4–9 | `ni_ep` | six bytes; not the Ethernet address (5.5) |
| 10–11 | `ni_simm` | how the ROM writes the board's memory down |
| 12–13 | `ni_adobe` | |
| 14–16 | `ni_pot` | the tests at power-on; byte 14's bits in 5.3 |
| 17 | `ni_new_clock_chip` ($80), `ni_auto_poweron` ($40), `ni_use_console_slot` ($20), `ni_console_slot` ($18), `ni_use_parity_mem` ($04) | |
| 18–29 | `ni_bootcmd` | the boot command, NUL-terminated |
| 30–31 | `ni_cksum` | checksum |

**Checksum** [measured, 5.2]: sum = the fifteen big-endian 16-bit words of bytes 0–29 added
with end-around carry (after the additions, sum := (sum AND $FFFF) + (sum >> 16) until it
fits 16 bits). Bytes 30, 31 = NOT sum, high byte first. All sixteen words then add to $FFFF.

**Start image** — `init(memoryCode:)`. What the ROM writes to a blank chip [measured, 5.2],
with three choices of MacXT's. Bytes not listed are 0.

| RAM byte | Value | Basis |
|---|---|---|
| 0, 1, 2 | $94, $0F, $40 | the ROM's: `ni_reset` 9, `ni_allow_eject`, `ni_brightness` 61 |
| 10, 11 | `memoryCode`, high byte first | the ROM's for the board's memory: $FB6D with the NeXTcube's 64 MiB, $F249 with the NeXTstation Color's 32 MiB, $0249 with the turbo boards' 128 MiB. The values are board facts; the machine passes them in |
| 14 | $09 | MacXT's: "perform power-on system test" as the ROM has it, "verbose test mode" on, "DRAM tests" off. The ROM's is $11 (5.4) |
| 18, 19 | "sd" | MacXT's: start from the SCSI disk. The ROM's is "en", the network |
| 30, 31 | checksum | |

**Boot settings.** Each changes its field and remakes the checksum, also when the value
given is the one already there; nothing else changes.

- `verboseBoot`: bit $08 of byte 14 ("verbose test mode").
- `bootDrive`: bytes 18 and 19 as text; setting takes exactly two letters (anything else is a
  programming error and traps).
- `bootCommand`: bytes 18–29 up to the first NUL, as text; setting stores up to 11 characters
  and fills the rest of the twelve bytes with NUL; longer text is not stored.

A guest's own writes to the RAM go through the serial interface and are kept as written: the
guest makes its own checksum. `reset()` and `resetInterface()` do not touch the RAM.

### 3.3 Address map (7-bit address after the command byte)

| Address | Read | Write |
|---|---|---|
| $00–$1F | RAM byte | RAM byte |
| $20–$26 | T0–T6 | T(n) := value; then if clock control has START, set the time (3.7). |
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
- `reset()` (the machine's; the chip has a battery and no wire for it, as in MacXT2): status := 0;
  if clock control has START, latch the time; resetInterface. RAM, clock control,
  interrupt control and the offset are kept.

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
| `thePowerKeyShowsInterruptTrueUntilTheStatusIsRead` | The Power key: status $08 and the interrupt pin until the status is read, as the data sheet has the bit and the pin (`CLEANROOM_II.md` 2.1, 4.2); a reset drops it. |
| `LatchTests.swift` | The latch is reused while the instant is unchanged; every write to a time register makes the next latch a fresh one. |
| `blankChipHasBlankRAM` | `init()`: 32 zero bytes. |
| `startImageIsTheROMsButForThreeChoices` | The start image against the three images the ROMs were measured to write (5.2): equal but for bytes 14, 18, 19 and the checksum. |
| `checksumIsTheOneTheROMWrites` | The module's checksum over the ROM's bytes is the ROM's. |
| `bootSettingsChangeTheirFieldAndTheChecksumOnly` | `verboseBoot`, `bootDrive`, `bootCommand`: the field, the checksum, nothing else; 11 characters at most. |
| `keptBytesAreTakenAsGiven` | `clockRAM` takes 32 bytes as given and nothing else; resets keep them. |

In the application's tests, `romWritesABlankChipAsMacXTStartsOne` (opt-in: it needs the ROM
files) starts each of the four boards on a blank chip and compares what the ROM then writes
with the start image.

---

## Part 5 — What the ROM keeps in the RAM: evidence

Measured on MacXT in December 2026 by logging every transfer with the chip (address, value,
time) with ROM Rev 2.5 v66 (NeXTcube, NeXTstation Color) and Rev 3.3 v74 (the two turbo
boards), NeXTSTEP 3.3 and OPENSTEP 4.2, and by starting machines on RAM bytes chosen for the
run.

### 5.1 The layout

The debugging symbols of two programs on the NeXTSTEP 3.3 disk carry NeXT's `struct
nvram_info`, 32 bytes, each field with its bit position (from the most significant bit of
byte 0) and width:

`ni_reset` 0, 4 · `ni_alt_cons` 4, 1 · `ni_allow_eject` 5, 1 · `ni_vol_r` 6, 6 ·
`ni_brightness` 12, 6 · `ni_hw_pwd` 18, 4 · `ni_vol_l` 22, 6 · `ni_spkren` 28, 1 ·
`ni_lowpass` 29, 1 · `ni_boot_any` 30, 1 · `ni_any_cmd` 31, 1 · `ni_ep` 32, 48 ·
`ni_simm` 80, 16 · `ni_adobe` 96, 16 · `ni_pot` 112, 24 · `ni_new_clock_chip` 136, 1 ·
`ni_auto_poweron` 137, 1 · `ni_use_console_slot` 138, 1 · `ni_console_slot` 139, 2 ·
`ni_use_parity_mem` 141, 1 · `ni_bootcmd` 144, 96 · `ni_cksum` 240, 16.

### 5.2 A blank chip

Started on 32 zero bytes, each ROM reads them, then writes and reads back each bit of each
byte (1, 2, 4 … $80 to every address), tests the memory, and writes all 32 bytes anew:

| Board | Written |
|---|---|
| NeXTcube (64 MiB) | `94 0F 40 00` · six `00` · `FB 6D` · `00 00` · `11 00 00` · `00` · `65 6E` ("en") and ten `00` · `BA 13` |
| NeXTstation Color (32 MiB) | the same with `F2 49` for the memory and `C3 37` at the end |
| NeXTcube Turbo, NeXTstation Turbo Color (128 MiB) | the same with `02 49` and `B3 38` |

It then starts from the network ("Loading from network…"). The last two bytes are the sum of
3.2 in all three. Started on the same bytes with a boot command and a right checksum, the ROM
changes nothing and starts from the disk.

With the memory bytes 0 and a right checksum the ROM reports each group of sockets (on the
NeXTcube: "Memory sockets 0-3 configured for no SIMMs but have 16MB parity page mode SIMMs
installed", and so for 4-7, 8-11 and 12-15), writes the right bytes itself and goes on. So
the image carries each board's own, and the ROM says nothing.

### 5.3 The bits of byte 14

The ROM's `p` command asks about each setting and shows how it stands. Started with one bit
of byte 14 set at a time, it showed "yes" for exactly one question:

| Bit | The ROM's question |
|---|---|
| $01 | perform power-on system test |
| $02 | SCSI tests |
| $04 | loop until keypress |
| $08 | verbose test mode |
| $10 | DRAM tests |
| $20 | boot extended diagnostics |
| $40 | sound out tests |
| $80 | none |

### 5.4 What the tests cost

Guest seconds from power-on until the kernel first reads the chip, NeXTSTEP 3.3 from the hard
disk, the rest of the bytes as the ROM writes them:

| Byte 14 | NeXTcube | NeXTstation Color | NeXTcube Turbo | NeXTstation Turbo Color |
|---|---|---|---|---|
| $11, the ROM's own | 16.4 | 34.2 | over 36 | over 36 |
| $01 | 16.4 | 17.1 | 9.9 | 11.9 |
| $09, MacXT's | 16.9 | 19.9 | 10.7 | 12.7 |
| $0B, MacXT's before | 17.0 | 20.0 | 10.7 | 12.7 |

"DRAM tests" takes 17 to 26 seconds on three of the boards for memory that cannot fail, so
MacXT leaves it off. "SCSI tests" adds the two lines "Starting Extended Self Test…" and
"Extended SCSI Test" and 8 to 23 ms; MacXT now leaves it as the ROM has it, off. "verbose
test mode" is MacXT's Boot Mode setting.

### 5.5 What the earlier image had and no guest needs

The image MacXT started with before had three things the ROM's does not:

| Earlier | Tried without | Result |
|---|---|---|
| Bytes 4–9 a copy of the Ethernet address in the ROM (its bytes 8–13) | zero, with the network on | every frame sent carries the ROM's address as before (NeXTSTEP 3.3 on the NeXTcube and the NeXTstation Turbo Color, OPENSTEP 4.2 on the NeXTcube); the ROM shows the same "Ethernet address". The field is `ni_ep`, beside `ni_hw_pwd` |
| Byte 17 = $20 (`ni_use_console_slot`), on the turbo boards $A0 (and `ni_new_clock_chip`) | 0 | the same pictures on the main screen and on the NeXTdimension's, NeXTSTEP 3.3 with the board in the NeXTcube and the NeXTcube Turbo, 1200 million instructions. On the turbo boards the kernel itself reads the chip's status register and writes the byte back without $80 |
| Byte 14 = $0B | $09 | 5.4 |

### 5.6 The start image against the earlier one

900 million instructions, both systems on the four boards, pictures compared: six of the
eight are the same pixel for pixel; NeXTSTEP on the NeXTstation Color differs in 15 pixels and
OPENSTEP on it in 25, each in one small spot. A start from the floppy disk reaches the same
prompt, and a start from the OPENSTEP 4.2 CD-ROM on the NeXTstation Turbo Color the same
picture and registers.

### 5.7 What the guests do with the chip

The ROMs read and write one byte to a transfer; the kernels use bursts, of the 32 RAM bytes
from address 0 and of eight bytes from $20, and no burst was seen to run past the end of
either block. Addresses used: $00–$1F, $20–$27, $30 (read), $31 and $32 (written).

---

## Part 6 — Not modelled
The interrupt pin but for the Power key (`CLEANROOM_II.md`, 4.2), alarm (writes ignored), periodic interrupt, watchdog, power sense, power-down,
the clock-out pin, the turbo board's MCCS1850 clock chip.
