# NeXTInterfaceChip — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTInterfaceChip` of `Packages/MacXTBoard`: the NextBus interface chip
(NBIC) of a NeXTcube's CPU board — its Control and ID registers on the board's own bus, the
registers it shows the NextBus in its slot space — and which addresses are the NextBus's.

This document replaces the specification that was taken from the earlier code. Its rules come
from these places, and each rule says which:

- **[NBIC]** NeXT, *NextBus Interface Chip Specification* (1990; held): chapter 1,
  "Addressing the NBIC", and chapter 4, "NBIC Registers".
- **[ROM]** NeXT's ROMs: Rev 2.5 v66 at `$0100966A` and Rev 3.3 v74 at `$0100AD6C`.
- **[kernel]** NeXT's kernel (`/sdmach`, NeXTSTEP 3.3), read under its own symbols:
  `configure` at `$040172C6`, with `probe_rl`.
- **[measured]** Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTInterfaceChip/InterfaceChip.swift` | The value type `InterfaceChip`. |
| `Tests/NeXTInterfaceChipTests/InterfaceChipTests.swift` | Part 5. |

The slot chip of a NeXTdimension board is that board's own (NeXTdimension specification).

## Part 2 — Public interface

```
public struct InterfaceChip {
    public private(set) var control: UInt32
    public private(set) var identity: UInt32
    public private(set) var maskBit: Bool
    public init()
    public static func boardRegister(_ device: UInt32) -> UInt32?
    public func boardByte(_ offset: UInt32) -> UInt8?
    public mutating func setBoardByte(_ value: UInt8, _ offset: UInt32)
    public static func isNextBus(_ address: UInt32) -> Bool
    public static func slotRegister(_ address: UInt32) -> UInt32?
    public func slotByte(_ register: UInt32) -> UInt8
    public mutating func setSlotByte(_ value: UInt8, _ register: UInt32)
}
```

A reset of the machine is a new `InterfaceChip()`. Which boards have the chip, and whether its
two words are on the board's bus, are board facts (`hasNextBusSlots`, `chipInBoardSpace`).

## Part 3 — Behaviour

### 3.1 On the board's bus

"The NBIC Control register is located in the first word, and the NBIC ID register is located
in the" second [NBIC, the NCS* signal]; NeXT's software has them at `$02020000` and
`$02020004` [ROM, kernel]. `boardRegister` answers the offset 0–7 for those eight bytes and
nil for any other address.

- **Control** (offset 0–3, most significant byte first). Three bits [NBIC, figure 4-4]: 28
  IGNSID0, "Ignore Slot ID 0"; 27 STFWD, "Store Forward"; 26 RMCOL, "Read Modify Cycle
  Collision", which the chip sets and a written 1 resets. The register "can be both read
  from and written to by devices on the local bus". A write keeps bits 28 and 27; bit 26
  reads 0, no collision being possible here; the other bits read 0. At power up the register
  is `$08000000`: "At power up, [Store Forward] is enabled (set to 1)."
- **ID** (offset 4–7): bit 31 VALID, bits 30–16 the manufacturer's number, 15–0 the board's
  [NBIC, figure 4-2]. It "can only be written to by local bus devices": a write stores the
  byte; a read is not answered (`boardByte` gives nil, and the machine a bus error)
  [assumed: the specification says only that it cannot be read there]. It starts at 0: "When
  the board is powered on, the VALID bit is 0."

### 3.2 Over the NextBus

`isNextBus`: `$20000000`–`$7FFFFFFF` and `$F0000000`–`$FFFFFFFF`. "Each of [the slots] is
allocated 256 Mbytes of board address space at sXXXXXXXh"; "NeXT Computer backplane slots are
numbered 0, 2, 4, and 6", and with IGNSID0 a board "uses addresses for two slots"; the slot
space is "at address FsXXXXXXh" [NBIC]. So the boards beside the processor's are reached at
the addresses of slots 2 to 7, and every board's registers in the top sixteenth.

`slotRegister`: for `$F0FFFFE8`–`$F0FFFFFF`, the last 24 bytes of the CPU board's own slot
space, the address's low five bits; nil elsewhere. [NBIC, figures 1-9 and 4-3: Interrupt at
`FsFFFFE8`, Interrupt Mask at `FsFFFFEC`, the ID at `FsFFFFF0` to `FsFFFFFC`.]

- `$08` Interrupt: "merely holds the status of one bit, which is controlled by the SINT*
  signal from board logic". The CPU board asks the NextBus for no interrupt: 0.
- `$0C` Interrupt Mask: "a NextBus master can read and write" it. Its bit is bit 7 of the
  word's first byte, as the Interrupt register's is [NBIC, figure 1-9].
- `$10`, `$14`, `$18`, `$1C` ID: "each byte within the ID is mapped to byte 0 of a separate
  32-bit word", the most significant at `FsFFFFF0`.
- The other bytes of those words read 0 [assumed].
- Only the mask can be written: the Interrupt register and the ID "can only be read over the
  NextBus". A write anywhere else in the 24 bytes changes nothing [assumed: no error].

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every access to the chip's two words and to its slot
registers, and every access to NextBus space where no register is. Runs: the ROMs at their
monitor and both systems to the Workspace on the four boards, and both systems with a
NeXTdimension board on the two cubes. Raw logs and NeXT's code as disassembled:
`~/Documents/MacXT-provenance/evidence/i8`.

### 4.1 What the guests do

- Rev 2.5 ROM on the NeXTcube: a long read at `$02020000` through a read that survives a bus
  error; answered, it writes `$80000000` to `$02020004` and `$08000000` to `$02020000`.
- Rev 3.3 ROM and the kernels: a long read at `$F0FFFFF0` the same way. Answered, "NBIC
  present"; and if the machine type is 0 or 2 (not a turbo board) they write the two
  registers as above. On the NeXTcube Turbo nothing is written, and the ID stays 0.
- Then the ID words of slots 2, 4 and 6 (the long at `$FsFFFFF0` and, from the kernel, the
  three after it), which are not answered where no board is.
- Nothing else: the mask is never written, the Interrupt register and the Control register
  never read after the first probe.
- On the stations the probe is not answered and nothing follows.

### 4.2 One rule at a time

| Changed | Outcome |
|---|---|
| the ID readable on the board's bus | same pictures and accesses in six runs: nothing reads it there |

### 4.3 The earlier model and this one

Changed: the Control register is `$08000000` at power up, where it was 0, and keeps its two
bits, where it kept all thirty-two. Gone: bus errors through 64 KiB at `$02020000` (the chip
is its two words; what lies after them is the machine's to answer, as for the rest of the
device space); the bus error for a write to the Interrupt register or the ID over the
NextBus; the mask's seven other bits.

Compared with the earlier module, final code, 16 runs: the same picture pixel for pixel but
for the minute of the clock in one, the same accesses to the chip in every one, and with a
NeXTdimension the board's own screen the same.

### 4.4 Assumed

Marked in Part 3: the unanswered read of the ID on the board's bus, the zero bytes beside a
register's first byte, writes over the NextBus that change nothing.

## Part 5 — Tests

`InterfaceChipTests.swift`: the two words' addresses; the Control register at power up, as the
ROM writes it and bit by bit, and the ID write-only; the ID in the slot space, a byte to a
word; the Interrupt register and the mask; where the NextBus is and where the chip's
registers are.

The chip on the machine's bus is tested in the root `Tests/MacXTTests/NBICTests.swift` and in
MacXTMachine's `BoardFactsTests.swift`.

## Part 6 — Not modelled

- The Configuration register (set by resistors; not addressable).
- What the Control register's bits do: store-and-forward writes, the second slot's address
  space with IGNSID0, collisions.
- Interrupts across the NextBus through this chip (a NeXTdimension board's reach the
  processor by the machine's own path).
