# MC68HC68T1Clock — Clean Room II specification

| | |
|---|---|
| Module | `MC68HC68T1Clock` (target in `Packages/MacXTChips/Package.swift`, sources in `Clock/Sources/MC68HC68T1Clock/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

> **19 December 2026.** What this document said about the contents of the chip's RAM (the
> bytes a machine starts with, and the boot settings kept there) is withdrawn: it described
> the earlier code's image. That part was re-derived from NeXT's own material and from
> measurement and is specified in `CLEANROOM_SPEC.md` of this folder, section 3.2, with the
> evidence in its Part 5. Where this document touched it (sections 3, 4.8, 6 and 8.1) it now
> points there. The chip itself (sections 2 and 4.1 to 4.7) is as before.

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the file is organised, and what things are called inside it are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the device is

The Motorola MC68HC68T1 is a small real-time clock chip with 32 bytes of general RAM, spoken
to over a three-wire synchronous serial link (chip enable, clock, data in/out). Every
transfer starts with one command byte: its top bit says write (1) or read (0), the other
seven bits give a register address. After that, data bytes follow; the address moves on by
one after every byte ("burst"), wrapping inside the RAM block or the clock block. The clock
keeps seconds, minutes, hours (12- or 24-hour form), day of week, date, month and year in
packed BCD, and has status, clock-control and interrupt-control registers.

On NeXT machines the chip is reached through three bits of the system control register 2;
the ROM keeps its configuration (boot command, memory description, switches) in the RAM,
protected by a checksum, and NeXTSTEP reads the date at boot and
writes it when the user sets the time. Writing the power-down bit is how the machine
switches itself off.

In the emulator the chip is a pure value: it never touches hardware. Its time comes from
the host Mac clock (UTC, whole seconds) plus an offset the guest establishes by writing a
time, or from a fixed value a test or the host installs.

### 2.1 The data sheet, held since 24 December 2026

Motorola's data sheet MC68HC68T1/D, Rev 2 (1996), was not held when this document was written
from the code. It is now (`~/Documents/MacXT-provenance/manuals/clock`, with Renesas's sheet
for the part it sells under the same number, CDP68HC68T1, FN1547). Section 4 was read against it:

| Rule of section 4 | Data sheet |
|---|---|
| RAM at $00–$1F, clock at $20–$26, top bit of the address for a write (4.1, 4.2) | "Address and Data Format"; Table 1 |
| Commands with address bit 6 set are refused (4.1) | "A6 — Must be low (zero) for normal operation" |
| A burst goes from $1F to $00 and from $32 to $20 (4.3) | "After incrementing to $1F or $9F, the address wraps to $00 … the address wraps to $20 after incrementing to $32" |
| Seconds, minutes, date, month in BCD; hours with bit 7 for the 12-hour form and bit 5 for PM; Sunday is 1 (4.5, 4.6) | Table 1 and its notes |
| Status at $30: bits 7 and 5 read 0; a read clears every bit but $04 (4.2) | "Status Register (Read Only)": D7 and D5 are 0; "All bits except the power sense bit are reset after a read" |
| Status bit $08 is "interrupt true"; the interrupt pin is released by a read of the status (4.2) | "Interrupt True: … one of the three interrupts (power sense, alarm, or clock) is valid"; INT pin: "The status register must be read to reset the interrupt output" |
| Clock control at $31: bit 7 lets the clock run (4.4) | "Start–Stop: A high written into this bit enables the counter stages" |
| Interrupt control at $32: bit 6 is power down (4.2) | "Power–Down: A high in this location initiates a power–down" |

Where the module is not the data sheet's chip, on purpose:

- **The year.** Table 1 gives 00 to 99. The module lets the tens digit run past 9 because
  NEXTSTEP reads the byte so (4.5).
- **Power-on.** A power-on reset clears the clock control register (the clock stands) and sets
  status bit $10, "first time–up". The module starts as a chip that has been on its battery:
  clock control $80, status 0.
- **The alarm** ($28–$2A, write only), the periodic interrupt, the watchdog and the power
  sense are not modelled; NeXT's software writes 0 to the interrupt control register
  (measured: every start of both systems on the four boards).

MacXT2 was read for the Power key's bit on 24 December 2026 (`RealTimeClockChip.swift`). It is
no help for this chip, because it has the other of NeXT's two clock chips, Motorola's MCCS1850,
whose status register reads with bit 7 set and which counts seconds in binary. NeXT's ROM and
kernel tell the two apart by that bit. For the MCCS1850 the kernel's `_rtc_intr` looks at the
bits one by one and takes bit 0 for the key, which it answers through the control register
(`$0409EB78`–`$0409EB90`); for this chip, bit 7 clear, it returns at once that the key was
pressed (`$0409EB22`–`$0409EB24`, `$0409EB98`). So NeXT's software names no bit of the
MC68HC68T1 for the key, and "interrupt true" alone stays assumed (4.2).

## 3. Public interface (fixed)

```swift
public struct RTCSerial {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case powerDown
        public var description: String
    }
    public init()
    public init(memoryCode: UInt16)                 // CLEANROOM_SPEC.md 3.2
    public static let followTicks = 8
    public var clockRAM: [UInt8] { get set }        // the 32 RAM bytes; set takes exactly 32
    public var verboseBoot: Bool { get set }        // CLEANROOM_SPEC.md 3.2
    public var bootDrive: String { get set }        // CLEANROOM_SPEC.md 3.2
    public var bootCommand: String { get set }      // CLEANROOM_SPEC.md 3.2
    public var seconds: Int { get set }
    public mutating func advanceSecond()
    public mutating func reset()
    public mutating func resetInterface()
    public mutating func startInterface()
    public mutating func exchange(_ input: Bool) throws -> Bool
}
```

`description` texts, byte-exact:
- `command(c)`: `Unimplemented RTC command: 0x` followed by `c` in lowercase hexadecimal with
  no leading zeros (`0x40`, `0xdf`, `0x5a`).
- `powerDown`: `RTC power down requested`.

The host compares errors by their description string, so the texts are part of the contract.

## 4. Programming model

Notation: "BCD of n" is the byte with tens digit in the high nibble and units digit in the
low nibble. "Value of a BCD byte b" is (high nibble × 10) + low nibble, computed without any
validity check (so $C6 has value 126).

### 4.1 Serial transfer

`exchange(bit)` is one clock of the serial line: the host gives the bit it drives, the chip
returns the bit it drives back. Bits travel most significant first.

**Command byte.** The first eight exchanges after `resetInterface()` (or after power-on)
assemble the command byte. Each of these exchanges returns its own input bit.
- When the eighth bit would complete a command whose bits 6..5 are `10` (that is, commands
  $40–$5F and $C0–$DF, which address the extended RAM this chip variant lacks), the call
  throws `Unsupported.command(c)` with the complete byte, and nothing changes: the chip is
  still waiting for the eighth bit, so the host may offer it again. **[compat]**
- Otherwise the command is accepted: top bit 0 opens a read transfer, 1 a write transfer, at
  address (command & $7F). The direction then holds until `resetInterface()`.

**Read transfer.** Each data byte is fetched from the current address at the first of its
eight clocks (any read side effect happens then), and shifted out top bit first; the input
bits are ignored. After the eighth clock the address advances (4.3).

**Write transfer.** Eight input bits are collected (each exchange returns its input bit).
Only when the eighth arrives is the byte stored at the current address, after which the
address advances. A byte left incomplete by `resetInterface()` is dropped without effect.
If storing the byte throws (power-down, 4.2), the transfer is left wedged: every further
exchange just echoes its input and stores nothing until `resetInterface()`. **[compat]**

**`resetInterface()`** abandons whatever transfer was in progress and makes the next
exchange the first bit of a new command byte. It touches no register.

**`startInterface()`** (chip enable going active) latches the time (4.5) if the clock is
running; otherwise it does nothing. It does not disturb a transfer in progress: a byte
already being shifted out keeps its old value.

### 4.2 Address map

| Address | Reading gives | Writing does |
|---|---|---|
| $00–$1F | RAM byte | stores the RAM byte |
| $20 | seconds | see 4.4 |
| $21 | minutes | see 4.4 |
| $22 | hours | see 4.4 |
| $23 | day of week (1 = Sunday … 7 = Saturday) | see 4.4 |
| $24 | date (day of month) | see 4.4 |
| $25 | month | see 4.4 |
| $26 | year | see 4.4 |
| $30 | status, masked with $5F; afterwards every status bit except $04 is cleared | nothing |
| $31 | clock control (reset value $80; bit 7 = clock running) | see 4.4 |
| $32 | interrupt control | stores the byte; if it has bit 6 (power down), the store happens and then `powerDown` is thrown |
| anything else ($27–$2F, $33–$7F) | 0 | nothing |

`pressPowerKey()` sets status bit $08, "interrupt true"; `interrupts`, the chip's interrupt pin, is on
while it is set. Reading $30 clears it, and so does `reset()`. Nothing else sets a status bit, so $30
otherwise reads 0. (Added 23 December 2026. The keyboard's Power key is wired to this chip. NEXTSTEP
3.3's `_rtc_intr`, $0409EB04, reads $30 and, bit 7 clear as on this chip, takes any interrupt for
the key, whichever bit is set. The bit's name and place, and that the read releases the pin, are the
data sheet's (2.1). The data sheet has three sources for an interrupt, power sense, alarm and the
periodic one, each with a bit of its own beside "interrupt true"; which of them the key is on NeXT's
board no document held says, and NeXT's software leaves all three switched off. So that "interrupt
true" comes alone is **[assumed]**; the kernel does not look.)

### 4.3 Burst addressing

After each data byte the address goes up by one, except: $1F is followed by $00, and $32 is
followed by $20. All other addresses simply increment, so a read starting at $26 continues
through the unused $27–$2F (zeros) into $30, $31, $32 and then wraps to $20. A write
transfer stays a write across the wrap.

### 4.4 Writing the clock

**Time registers ($20–$26).** The byte is stored as written. If the clock is running, the guest's time is then adopted
(below). If it is stopped, the byte simply sits in the register until something latches over
it.

**Clock control ($31).** The byte is stored as written. If it turns bit 7 on while it was
off, the guest's time is adopted. Turning bit 7 off freezes the registers: no latching happens
while it is clear (`startInterface` does nothing).

**Adopting the guest's time.** Read the registers as a calendar instant: year = 1900 + value
of $26, month = value of $25, day = value of $24, hour from $22 (4.6), minute = value of $21,
second = value of $20. Count the seconds from 1970-01-01 00:00:00 to that instant in the
proleptic Gregorian calendar, using the widely published days-from-civil arithmetic
(H. Hinnant) with no field validation: whatever that arithmetic gives for out-of-range
fields is what is used. **[compat]** The day-of-week register plays no part. The offset
becomes that count minus the current clock seconds (4.7, "reading the time"). The offset is
kept until the next adoption, through `reset()`.

### 4.5 Latching (copying the time into the registers)

Let s = current clock seconds (4.7) + offset. Split s into whole days counted with floor
division (so −1 is the last second of 1969-12-31) and the second within the day. Fill:

| Register | Value |
|---|---|
| seconds, minutes | BCD |
| hours | 4.6, in the mode given by the hours register's bit 7 as it stands |
| day of week | BCD of 1…7, Sunday = 1; 1970-01-01 is a Thursday (5) |
| date, month | BCD |
| year | y = calendar year − 1900; high nibble = (y ÷ 10) & $F, low nibble = y mod 10 |

The year form lets the tens digit run past 9: 2000 is $A0, 2026 is $C6, 3000 is $E0.
NEXTSTEP 3.3's kernel reads it so: `_rtc_get` puts the byte through `_bcd_to_byte` ($0409E65C), ten
times the high four bits and the low four, and `_tm_to_sec` counts it from 1900.
**[compat]** A guest can make a year before 1900 (month 0 of the year 0 is December 1899): the
division by 10 then rounds down, so that 1899 is $F9. This is MacXT's own: the data sheet's year
is 00 to 99 (Table 1) and the chip has no form for a year before its century. What matters is that
the machine goes on; the earlier code stopped the whole program there.

Latching twice for the same s gives the same registers; a latch always overwrites values
the guest wrote while the clock was stopped.

### 4.6 Hours

The hours register's bit 7 selects 12-hour form.
- 24-hour: BCD of the hour 0–23.
- 12-hour: $80, plus $20 for hours 12–23 (PM), plus BCD of the clock-face hour 1–12.
  Midnight is $92, 1 AM $81, noon $B2, 1 PM $A1, 11 PM $B1.
- Reading back a 12-hour value: the value of (byte & $1F) taken modulo 12, plus 12 if
  bit 5 is set.

Writing the hours register is therefore how the guest switches form; the instant is kept
because adoption decodes the written byte in the form it announces.

### 4.7 The clock's seconds

The chip remembers: an optional fixed time (set through `seconds`), an optional anchor (a
host time sample), and a count of machine ticks since the anchor.

- **Setting `seconds`** installs the fixed time. There is no way to remove it again.
- **`advanceSecond()`**: with a fixed time, adds 1 to it. Without, adds 1 to the tick count.
- **Getting `seconds`** (does not change anything): the fixed time if there is one;
  otherwise, if there is an anchor and fewer than `followTicks` ticks have been counted since
  it, the larger of (host now) and (anchor + ticks); otherwise host now.
- **Reading the time** (used by latching and by adoption): if there is no fixed time and
  there is no anchor yet or the tick count has reached `followTicks`, first take a new anchor
  = host now and set the tick count to 0. Then get `seconds` as above.

Effect **[compat]**: a machine that runs faster than real time sees its own seconds tick
between reads (the ROM times the clock against the CPU), never sees a time behind the Mac's,
and is pulled back to the Mac's time after eight of its seconds. "Host now" is the current
UTC time in whole seconds since 1970, truncated.

### 4.8 Power-on and reset

**`init()`**: RAM all zero, time registers all zero (no latch is done; they
read zero until the first latch), status 0, clock control $80, interrupt control 0, offset 0,
no fixed time, no anchor, ready for a command byte.

**`init(memoryCode:)`**: the same, with the RAM holding the start image of
`CLEANROOM_SPEC.md` 3.2.

**`reset()`** (the machine's): the chip has a battery and no wire for it, so clock control stays as
it is [MacXT2]; a running clock latches the time with the existing offset, a stopped one keeps what
was written to it; status becomes 0; the interface is reset as by `resetInterface()`. RAM,
interrupt control, offset and the fixed time are kept.

## 5. How MacXT uses it

`BoardRegisters` owns one `RTCSerial`, created with the memory code of the board's facts. Byte 2 of system control register 2 carries the serial pins:
bit 0 chip enable, bit 1 clock, bit 2 data. When a write leaves chip enable clear the board
calls `resetInterface()`. When chip enable goes from clear to set it calls
`startInterface()`. While enabled, a write that takes the clock bit from 1 to 0 calls
`exchange` with the written data bit and stores the returned bit back into bit 2.
A board reset calls `reset()`. The board calls `advanceSecond()` once per emulated second
of its microsecond counter, and exposes `seconds` read/write as `clockSeconds` (tests and
the deterministic harness fix the time through it). `EmulatorSession` and the headless runner
recognise a thrown error whose description equals `String(describing: RTCSerial.Unsupported.powerDown)`
as the guest switching the machine off.

## 6. Test vectors

Notation: "read A×n" = `resetInterface()`, command A, then n bytes clocked out; "write A: …"
= `resetInterface()`, command A|$80, then the bytes. Bytes are hex.

| # | Steps | Expected |
|---|---|---|
| 1 | `init(memoryCode: $FB6D)`; read $00×32 | `94 0F 40 00`, six `00`, `FB 6D 00 00 09 00 00 00 73 64`, ten `00`, `B4 1D` |
| 2 | `init(memoryCode: $F249)`; bytes 10, 11, 30, 31 | `F2 49 BD 41` |
| 3 | `init(memoryCode: $0249)`; bytes 10, 11, 30, 31 | `02 49 AD 42` |
| 4 | `init()`; read $20×7; read $30×3 | `00×7`; `00 80 00` |
| 5 | seconds = 1_796_304_645; `reset()`; read $20×7 | `45 30 13 05 03 12 C6` |
| 6 | after 5: read $30×4 | `00 80 00 45` (wrap $32→$20) |
| 7 | after 5: read $26×12 | `C6`, nine `00` ($27–$2F), `00 80` |
| 8 | command $40; command $DF | throws, descriptions `…0x40`, `…0xdf` |
| 9 | bits 1,1,0,0,0,0,0 then 1, then 0 | first throws `command(0xC1)`, retry throws `command(0xC0)` (state unchanged) |
| 10 | write $1E: AA BB CC; read $1E×3; and the 16 return bits of a write command $81 + data $AA | `AA BB CC` (via $00); returns echo the inputs |
| 11 | after 5: write $20: 58 59 23 07 02 07 88; seconds += 10; `startInterface()`; read $20×7; then `reset()` and read again | `08 00 00 01 03 07 88` both times |
| 12 | after 5: write $22: 81; read $22×1; `startInterface()`; read $22; seconds += 43200; `startInterface()`; read $20×7 | `81`; `81`; `45 30 A1 05 03 12 C6` |
| 13 | seconds = −1 / 0 / 86399 / 951_782_400 / 32_519_232_000, each `reset()`, read $20×7 | `59 59 23 04 31 12 69` / `00 00 00 05 01 01 70` / `59 59 23 05 01 01 70` / `00 00 00 03 29 02 A0` / `00 00 00 02 30 06 E0` |
| 14 | seconds = 0, `reset()`; write $31: 00; write $20: 59; read $20×7; `startInterface()`; read; `reset()`; read; read $31 | `59 00 00 05 01 01 70` twice; then `00 00 00 05 01 01 70`; `80` |
| 15 | seconds = 0, `reset()`; write $31: 00; write $20: 30 15; write $31: 80; seconds = 5; `startInterface()`; read $20×7 | `35 15 00 05 01 01 70` |
| 16 | seconds = 0, `reset()`; write $31: 00; write $20: FF×7; read $20×7 | `FF FF FF FF FF FF FF` |
| 17 | seconds = 0, `reset()`; write $23: FF; read $20×7; `startInterface()`; read | `00 00 00 07 01 01 70`; `00 00 00 05 01 01 70` |
| 18 | write $32: 40 | throws `powerDown` ("RTC power down requested"); read $32 = `40` |
| 19 | command $B2, data $41 (throws), then data $77, $66; read $32 | `41` (later bytes absorbed) |
| 20 | write $05: A5; command $85 + 7 bits; read $05 | `A5` |
| 21 | seconds = 100; `advanceSecond()` ×2; `seconds`; `followTicks` | 102; 8 |
| 22 | seconds = 0, `reset()`; write $31: 00 00 42 17; read $20×2; read $31×2 | `42 17`; `00 00` |
| 23 | read $60×1, $7F×2, $27×1 | `00`, `00 00`, `00` |

## 7. Not modelled

The interrupt pin and its sources (alarm, periodic interrupt, power sense, watchdog); the alarm
registers (writes ignored, reads 0); the clock-out pin; real power-down (only reported by the
throw); status bits; sub-second timing; the extended-RAM chip variants; the separate clock chip
of later turbo boards (only its RAM flag at byte 17 is set).

## 8. Verbose / graphical boot extension [compat]

This additive contract supplements the checkpoint baseline and sections 3–6; it must
survive Clean Room II rewrites. It does not assert the API existed at the baseline tag.
Evidence paths record extraction sources, not required reading for the implementer.
The complete boot-mode contract is supplied here without relying on Clean Room I.

### 8.1 RTC behavior

`verboseBoot` is specified in `CLEANROOM_SPEC.md` 3.2 (bit $08 of RAM byte 14, the ROM's
"verbose test mode"; the checksum is remade on every assignment). A chip made with
`init(memoryCode:)` starts verbose ($09 at byte 14); graphical gives $01. A chip made with
`init()` has blank RAM and the getter is false. Both RTC reset operations preserve RAM and
the mode. Guest serial writes remain raw RAM writes, without automatic checksum repair.

### 8.2 Application integration

Source paths below are relative to `Packages/MacXTCore/Sources/MacXTCore/` at repository root.

1. `NeXTBus.verboseBoot: Bool` forwards to `board.rtc.verboseBoot`; it is not a separate
   cached value (`NeXTBus.swift:221–224`).
2. The published session preference defaults to true and calls `remember()` on change.
   Remembering is conditional on persistence being enabled, restoration being finished,
   and any required SSD pair being valid (`EmulatorSession.swift:120,338–342`).
3. `MachineSetup.verboseBoot: Bool?` defaults to nil, with Codable key `verboseBoot`.
   Exporting session setup uses nil for verbose and false for graphical; restoring uses
   the stored value or true if nil. Legacy records without the key therefore remain
   verbose (`MachineSetup.swift:42–67`; `EmulatorSession.swift:285–327`).
4. Last-session restoration and named-machine save/select carry this field with the setup
   (`EmulatorSession.swift:200–224`; `MachineSetup.swift:148–155,203–217`).
5. The top-level `Boot` menu contains an inline `Boot Mode` picker: `Verbose` = true,
   `Graphical` = false, with notice `Applies on Next Start (Not Reset)`. It binds to the
   focused session; with none, it is disabled and falls back to verbose
   (`MacXTApp.swift:209–218,281–289`).
6. New-machine construction applies the preference through `machine.bus.verboseBoot`
   before starting the emulator. Changing the preference does not change the running
   machine. Session Reset requests an emulator reset, not a rebuild or reapplication
   of the new preference (`EmulatorSession.swift:120,530–545,574–581,627`).

### 8.3 Acceptance coverage

The root `Tests/MacXTTests/BootModeTests.swift`:

1. `bootModePreservesNVRAMAndChecksum`: every machine type, the chip made with the board's
   memory code; starts verbose. Select false, true, false with RTC reset each time. Serial reads
   return byte 14 = $01, $09, $01; other payload bytes unchanged; folded checksum sum $FFFF.
2. `bootModePersistsAndRestoresLegacyDefault` (lines 36–55): fresh session verbose;
   graphical survives last-session restoration and named-machine selection; empty setup
   Codable round trip retains nil and restores verbose.
3. `bootModeSurvivesMachineReset` (lines 57–67): every machine type preserves false and
   true through `NeXTMachine.reset()` with a synthetic ROM.
4. `bootModeRealBoot` (lines 69–109): opt-in false/true cases copy the disk to temporary
   storage and require OCR `File Viewer` within 240 seconds and two billion instructions.

The real-boot test is enabled by `MACXT_BOOT_MODE_HD` and also requires
`MACXT_BOOT_MODE_ROM`. It uses a 68040, writable SCSI target 0, floppy enabled
and ten-million-instruction slices with idle skipping.
Presence of `MACXT_BOOT_MODE_TURBO` selects monochrome Turbo; `MACXT_BOOT_MODE_WIDE`
selects 1920×1080. `MACXT_BOOT_MODE_SSD` supplies an optional PV disk copied to temporary
storage. The SCSI clock uses host time; a user network is attached at speed 1000 and stopped
on exit (lines 77–95). Skipped cases are not successful real boots. Run the root test target
filtered to `bootMode`; RTC package-only tests do not cover application persistence.
Preserve existing tests, public/package interfaces and unrelated timing behavior.
