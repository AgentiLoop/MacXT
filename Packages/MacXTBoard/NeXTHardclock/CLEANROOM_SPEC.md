# NeXTHardclock — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTHardclock` of `Packages/MacXTBoard`: the system timer of a NeXT
board, a 16-bit counter at `$02016000` that counts microseconds down to an interrupt.

No manual for the timer is held. This document replaces the specification that was taken from
the earlier code. Its rules come from these places, and each rule says which:

- **[NetBSD]** NetBSD's next68k port: `dev/clockreg.h` (`struct timer_reg`,
  `TIMER_REG_ENABLE`, `TIMER_REG_UPDATE`, `TIMER_REG_MAX`) and `next68k/clock.c` (BSD licence).
- **[ROM]** NeXT's ROMs: the system timer test, Rev 3.3 v74 at `$0100534E` and Rev 2.5 v66 at
  `$01003B98`, with its interrupt routine (`$01005338`). NeXT's *System Test Error Codes*
  names its two failures: C2 "System timer can't be set", C3 "System timer interrupt doesn't
  work".
- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk, read under the names of its
  own symbol table: `clock_timer_init` (`$04016A84`), `_set_timer` (`$0409F308`), the timer's
  interrupt routine (`$0409F71C`).
- **[NeXT]** NeXT's `m68k/intr.h`: `I_TIMER`, bit 29, level 6.
- **[measured]** what the ROMs and the systems were seen to do: Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTHardclock/Hardclock.swift` | The value type `Hardclock`. |
| `Tests/NeXTHardclockTests/HardclockTests.swift` | Part 5. |

It depends on nothing. Time is the machine's count of microseconds, handed to every call.

## Part 2 — Public interface

```
public struct Hardclock {
    public static let interrupt: UInt32 = 0x2000_0000
    public private(set) var deadline: UInt64?
    public init()
    public mutating func reset()
    public static func register(_ address: UInt32) -> Int?
    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64)
    public mutating func advance(now: UInt64, interrupts: inout UInt32)
}
```

`interrupts` is the board's interrupt status word, of which the module owns `interrupt`.
`deadline` is the microsecond the running counter reaches 0 at, nil while it does not count:
the machine calls `advance` no later than that.

## Part 3 — Behaviour

### 3.1 Registers

`register` answers 0 for `$02016000`, 1 for `$02016001`, 4 for `$02016004` and nil for every
other address [NetBSD: `msb`, `lsb`, two bytes of padding, `csr`; kernel: `timer_high`,
`timer_low` and `timer_csr` are set to those three addresses; measured: nothing else is
touched].

- 0 and 1, written: the high and the low byte of the count that the counter takes at an
  update and at each turn (the "count bytes").
- 0 and 1, read: the high and the low byte of the counter [ROM: the C2 check reads back there
  what it wrote, after an update].
- 4, written: bit 7 "enable", bit 6 "update" [NetBSD's names; ROM and kernel write `$80`,
  `$40`, `$C0` and 0].
- 4, read: bit 7 as written, the rest 0; and the timer's interrupt is taken back [kernel: the
  interrupt routine reads the byte and does nothing else to the timer; ROM: its routine reads
  it and writes 0, and the C3 check then expects bit 7 clear; measured, 4.2].

### 3.2 The counter

- A write of the control byte with "update" puts the count bytes' value into the counter;
  without it the counter keeps what it holds [ROM: `$40` alone, then the read-back].
- While "enable" is set the counter goes down by one each microsecond [NetBSD: the count for a
  tick is 1000000 / hz; ROM: 1000 written, the interrupt expected within a delay of 1100;
  kernel: `_set_timer` divides nanoseconds by 1000]. While it is clear the counter stands.
- When the counter reaches 0 the interrupt is raised, the counter takes the count bytes'
  value again and goes on [kernel: after `$C0` it writes `$FFFF` to the count bytes "for the
  turn after"; measured: left alone the interrupt comes again 65535 microseconds later].
- A counter that stands at 0 when it is enabled, or that takes 0 at a turn, counts nothing
  and raises nothing [assumed: the ROM never enables a count of 0 for longer than two
  instructions and the kernel never writes less than 500].
- The interrupt, once raised, stays until the control byte is read. A write of the control
  byte does not take it back [assumed; 4.2].

`reset()`: the count bytes, the counter and the control byte 0, nothing pending in the
module (the machine clears the interrupt status itself).

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every read and write of the three registers with its value,
every interrupt raised and whether one was still standing. Runs on the four boards: the ROM
alone at its monitor (its system test), NeXTSTEP 3.3 and OPENSTEP 4.2 to the Workspace, and
both on the NeXTcube and the NeXTcube Turbo with a NeXTdimension board. Raw logs and NeXT's
routines as disassembled: `~/Documents/MacXT-provenance/evidence/i8`.

### 4.1 What the guests do

- **The ROM's test.** `$80` and 0 to the control byte. For every value from 0 to `$FFFF`: the
  low byte, the high byte, the low byte again, `$40` to the control byte, then the two bytes
  read and compared (C2). Then 0 to the control byte, 1000 to the count bytes, `$C0`; a delay
  of 1100; the interrupt routine has read the control byte and written 0; the ROM reads the
  control byte and fails (C3) if bit 7 is set.
- **The kernel** (`clock_timer_init`): control 0, `$FFFF` to the count bytes, `$C0`. Then
  for each wait (`_set_timer`): control 0; low byte `$FF`; the count's high byte, its low byte
  (not less than 500, not more than 65535); control `$C0`; `$FF` to both count bytes. Its
  interrupt routine reads the control byte. A NeXTSTEP start to the Workspace sets the timer
  7,478 times and takes 5,350 interrupts on a NeXTcube.
- The counter is read only by the ROM's C2 check, never while it runs.
- On the boards that are not turbo the kernel clears SCR2's "timeripl7" first.

### 4.2 One rule at a time

Each rule of the earlier module was taken out by itself and six runs repeated.

| Changed | Outcome |
|---|---|
| reading the control byte does not take the interrupt back | NeXTSTEP and OPENSTEP stop early in their start, the routine entered without end (18 million reads of the control byte) |
| a write of the control byte does not take the interrupt back | same pictures; under OPENSTEP one read of the control byte more in some 3,700 |
| the three registers once, instead of repeated every 8 bytes up to `$02017FFF` | same |
| the count bytes read back instead of the counter | same (nothing reads a running counter) |

"Same" is the same picture pixel for pixel and the same count of interrupts and of reads of
the control byte.

### 4.3 The earlier model and this one

Gone: the repeats of the registers; the counter's `$FFFF` after a reset; the taking back of
the interrupt by every write of the control byte. The rest is the same counter, written again
from the sources above: one rule for every write of the control byte (the counter is brought
up to the moment, then takes the count bytes with "update", and counts or stands by "enable").

Compared with the earlier module, final code, 16 runs (the monitor and both systems on the
four boards, both systems with a NeXTdimension on the two cubes): the same picture pixel for
pixel but for the minute of the clock in one. The interrupts and reads of the control byte
are the same in number under NeXTSTEP and at the monitor, and within 1.1% under OPENSTEP,
which sets the timer anew while an interrupt stands more often.

### 4.4 Assumed

- A count of 0 (3.2).
- That a write of the control byte leaves a standing interrupt alone (3.2).
- What a running counter reads: its count at that microsecond. Nothing reads it then.
- Bit 6 of the control byte reads 0.

## Part 5 — Tests

`HardclockTests.swift`: the three addresses; the ROM's C2 check over values across the range;
the ROM's C3 check with its routine; the kernel's `_set_timer`, the turn after it and a
timer set again while its interrupt stands; a counter stopped and enabled again; counts of 0
and `reset`.

The timer on the machine's bus, with the interrupt's level, is tested in the root
`Tests/MacXTTests/BoardRegisterTests.swift`.

## Part 6 — Not modelled

- SCR2's "timeripl7" is the machine's (MacXTMachine specification, 3.4.1).
- The two bytes between the count and the control byte, and anything after it.
