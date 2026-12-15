# NeXTHardclock — Clean Room II specification

| | |
|---|---|
| Module | `NeXTHardclock` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTHardclock/Sources/NeXTHardclock/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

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

The NeXT CPU board has a programmable interval timer of 16 bits that counts once per
microsecond. Software loads a reload value, starts the timer, and gets an interrupt every
time the count runs out; the count then starts again from the reload value. NeXTSTEP uses it
as its scheduler tick; the ROM power-on test checks that it counts and interrupts.

In the emulator the timer is driven by its host: it never looks at a clock. Every operation
that depends on time is given the current time in microseconds (`now`, never decreasing),
and the timer tells the host the next time it needs attention.

## 3. Public interface (fixed)

```swift
public struct Hardclock {
    public static let interrupt: UInt32            // == 0x2000_0000 (interrupt-status bit 29)
    public private(set) var deadline: UInt64?      // next expiry, nil when none is scheduled
    public init()
    public mutating func reset()
    public static func register(_ address: UInt32) -> Int?
    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32)
    public mutating func advance(now: UInt64, interrupts: inout UInt32)
}
```

`interrupts` is the host's interrupt-status word. The timer only ever sets or clears its own
bit (`interrupt`); every other bit must come back unchanged.

## 4. Programming model

### 4.1 Registers and where they are

The timer answers in the physical range $02016000 up to but not including $02018000. Within
every 8 bytes of that range, three byte offsets are live:

| Offset (address mod 8) | Register |
|---|---|
| 0 | reload value, high byte |
| 1 | reload value, low byte |
| 4 | control/status (CSR) |

`register(address)` gives the offset for a live address and nil for anything else (other
offsets, or outside the range). The host passes that offset back to `readByte`/`writeByte`.
For those two calls, any offset other than 0 or 1 is treated as the CSR.

### 4.2 CSR bits

| Bit | Meaning |
|---|---|
| $80 | Run. The timer counts while it is set. |
| $40 | Load strobe. Writing it copies the reload value into the count. It is never kept: the CSR never reads back with $40 set. |
| others | Kept as written, no effect. |

### 4.3 What the timer remembers

The reload value, the CSR, a period length (the count at the start of the current period;
$FFFF at power-on and after reset), and the time the current period began (0 at power-on).

The count visible at time t:
- stopped (Run clear), or period length 0: the period length itself;
- running: the period length minus the microseconds since the period began, floored at 0.

Reading the count never changes anything. **[compat]** (Real hardware is believed to lose
time on reads; the emulator deliberately does not.)

### 4.4 Behaviour

**Power-on (`init`)**: CSR 0, reload 0, period length $FFFF, period start 0, no deadline.

**`reset()`**: CSR 0, period length $FFFF, no deadline. The reload value and the period
start are kept. The interrupt bit is not touched.

**Reading**
- offset 0 / 1: high / low byte of the visible count at `now`;
- CSR: returns the CSR, and acknowledges the interrupt (clears `interrupt` in `interrupts`).

**Writing offset 0 / 1** replaces that byte of the reload value. Nothing else happens; a
running period is not affected.

**Writing the CSR** with value v. Let "was running" be the old Run bit and "count before" be
the visible count at `now` under the old settings.
- The CSR becomes v without the strobe bit.
- If v has the strobe, the period length becomes the reload value.
- If v has Run and (v has the strobe, or the timer was not running): a new period starts at
  `now` and the deadline becomes `now` + period length — but only if the period length is
  not 0. With a zero length nothing is scheduled and an existing deadline is left as it was.
  **[compat]**
- If v lacks Run and the timer was running: the period length becomes "count before" (the
  count freezes where it was) and the deadline is removed. This applies even if v also had
  the strobe — the frozen count wins over the reload value. **[compat]**
- Writing Run while already running and without the strobe changes nothing about timing.
- Every CSR write acknowledges the interrupt (clears `interrupt`).

**`advance(now:)`**: if there is a deadline and `now` has reached it:
- set `interrupt`;
- the period length becomes the reload value;
- the new period begins at the old deadline (not at `now`), so periods do not drift;
- the new deadline is old deadline + period length, or none if the length is 0.
Only one expiry is handled per call. If the host is late by several periods, the new deadline
can already be in the past and the next call fires again.

## 5. How MacXT uses it

`BoardRegisters` owns one `Hardclock`, decodes bus addresses with `register(_:)`, passes its
microsecond clock as `now`, includes `deadline` in its next-event computation and calls
`advance` when that event comes. A hardware reset of the board calls `reset()`.

## 6. Test vectors

Times are microseconds; `I` is the interrupt bit; other bits of `interrupts` start set to
$5555_0000 and must stay so.

| # | Steps | Expected |
|---|---|---|
| 1 | `register` of $02016000, $02016001, $02016004, $02017FF8 | 0, 1, 4, 0 |
| 2 | `register` of $02016002, $02016005, $02015FFF, $02018000 | nil each |
| 3 | write reload $00/$10; CSR ← $C0 at t=100 | deadline 116 |
| 4 | after 3: read offsets 0 and 1 at t=104, twice | 0, 12, 0, 12 |
| 5 | after 3: `advance` at 115 | nothing; deadline 116; I clear |
| 6 | after 3: `advance` at 116 | I set; deadline 132 |
| 7 | after 6: read CSR | $80; I cleared |
| 8 | reload $10, CSR ← $C0 at 0; CSR ← $00 at 4 | deadline nil; count reads 12 |
| 9 | after 8: `reset()`; read count | $FFFF |
| 10 | after 9: CSR ← $C0 at 60 | deadline 76 (reload $10 survived reset) |
| 11 | reload 0; CSR ← $C0 at 10 | deadline nil, count reads 0 |
| 12 | reload $10, CSR ← $C0 at 0; CSR ← $80 at 5 | deadline stays 16 |
| 13 | reload $10, CSR ← $C0 at 0; CSR ← $40 at 5 | deadline nil; count reads 11 (frozen, not 16) |
| 14 | reload $10, CSR ← $C0 at 0; `advance` at 50 | deadline 32 (from 16, not 50); next `advance` at 50 → 48; then → 64 |
| 15 | reload $10, CSR ← $C0 at 0; change reload to $20; `advance` at 16 | deadline 48 |

## 7. Not modelled

Sub-microsecond timing, bus wait states, any CSR bit other than Run and strobe.
