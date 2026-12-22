# NCR53C90SCSI — Behavioural Specification (re-derived December 2026)

Subject: the module `NCR53C90SCSI` of `Packages/MacXTChips`: the NCR 53C90A SCSI controller
("ESP") as the one initiator on a bus of `SCSITarget`s, and the two registers NeXT's boards put
beside the chip.

This document replaces the specification that was taken from the earlier code. Its rules come
from three places, and each rule says which:

- **[manual]** NCR, *53C90A, 53C90B Advanced SCSI Controller* data manual (1989/1991; held as
  `53C90A-53C90B_Advanced_SCSI_Controller_1991.pdf`). Section names are the manual's.
- **[NetBSD]** `sys/arch/next68k/dev/espreg.h` (the two board registers and their bits) and
  `sys/dev/ic/ncr53c9xreg.h` (register and command numbers), BSD licence.
- **[measured]** what the ROMs and the kernels were seen to do: Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant; `$` marks hexadecimal.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NCR53C90SCSI/ESP.swift` | The value type `ESP`: the registers, interrupts, commands and the transfer in progress. |
| `Sources/NCR53C90SCSI/ChipCommand.swift` | `ChipCommand`: the command codes of 3.5 and when each is legal. |
| `Sources/NCR53C90SCSI/ByteQueue.swift` | `ByteQueue`: the FIFO of 3.3. |
| `Sources/NCR53C90SCSI/Nexus.swift` | `Nexus`: the target on the bus, its phase and its data (3.4). |
| `Tests/NCR53C90SCSITests` | Part 5. |

It depends on `SCSITargetKit` for the targets.

## Part 2 — Public interface

```
public struct ESP {
    public struct BusError: Error { public let address: UInt32; public let write: Bool }
    public enum Unsupported: Error, CustomStringConvertible { case command(UInt8), overlap(UInt8), message(UInt8) }
    public static let interrupt: UInt32            // $00001000, the board's interrupt bit for the chip
    public static func register(_ address: UInt32) -> UInt32?
    public init(targets: [Int: SCSITarget] = [:])  // IDs 0...6; others are dropped
    public subscript(target id: Int) -> SCSITarget? { get set }
    public mutating func reset(interrupts: inout UInt32)
    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8
    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws
    public var dmaIdle: Bool { get }
    public var dmaSending: Bool { get }
    public var dmaEnabled: Bool { get }
    public mutating func takeFlushRequest() -> Bool
    public mutating func dmaIn() -> UInt8?
    public mutating func dmaOut(_ byte: UInt8) -> Bool
    public mutating func dmaIn(atMost limit: Int) -> (bytes: SIMD16<UInt8>, count: Int)
    public mutating func dmaOut(_ bytes: SIMD16<UInt8>, count: Int) -> Int
    public mutating func dmaPassed(interrupts: inout UInt32)
    public var selectionRemaining: Int { get }
    public mutating func advanceMicrosecond(interrupts: inout UInt32)
    public mutating func pass(quietMicroseconds count: Int)
}
```

`interrupts` is the board's interrupt status word; the module sets and clears only its own bit.
`readByte` and `writeByte` throw `BusError` for an address that is no register (3.1).

## Part 3 — Behaviour

### 3.1 Addresses

`register(address)`: address − $02014000 when that is 0 to 15 (the chip's registers), $20 or
$21 (the board's); otherwise nil. [NetBSD for the base and the two board registers; measured:
no guest uses another address of the block, 4.1.]

### 3.2 The chip's registers [manual, "Register Set"]

| Register | Read | Write |
|---|---|---|
| 0, 1 | transfer counter, low and middle byte | transfer count, low and high byte |
| 2 | the oldest FIFO byte, which leaves the FIFO; 0 when it is empty | a byte into the FIFO (3.3) |
| 3 | command register (3.5) | a command (3.5) |
| 4 | status: bit 7 interrupt asserted, bit 6 gross error, bit 4 terminal count, bits 2–0 the bus phase (3.4); bits 5 and 3 read 0 | destination ID (bits 2–0 are used) |
| 5 | interrupt register (3.6) | selection time-out |
| 6 | sequence step (3.6) | — (synchronous period: no effect) |
| 7 | bits 7–5 the sequence step again, bits 4–0 the number of bytes in the FIFO | — (synchronous offset: no effect) |
| 8 | configuration 1 | configuration 1: any byte, read back as written. Bits 2–0 are the chip's own ID; bit 6 turns the reporting of bus resets off |
| 9, 10 | 0 | — (clock conversion and test: no effect; for the factor see 3.7) |
| 11 | configuration 2 | configuration 2: any byte, read back as written; no effect |
| 12–15 | 0 | — |

The transfer count, the transfer counter, the destination ID and the time-out are not changed
by a chip reset [manual; assumed for the counter, of which the manual says only that it is
loaded by DMA commands].

### 3.3 FIFO [manual, "FIFO Register", "Status Register" bit 6]

Sixteen bytes, first in first out. A byte written, or put in by a command, when sixteen are
held replaces the sixteenth and sets gross error; gross error does not interrupt. Flush and a
chip reset empty the FIFO; a SCSI bus reset does not.

### 3.4 The bus and its phases

No target is on the bus until a selection is answered (3.5). A selected target has executed
its command (`SCSITarget.execute`) and holds: the data it has to give, the number of data
bytes it wants, and its status byte. Its phase, as status bits 2–0 [manual, phase table]:

| Phase | Bits | When |
|---|---|---|
| data out | 0 | it still wants data bytes |
| data in | 1 | else: it still has data bytes to give |
| status | 3 | else: its status byte has not been taken |
| message in | 7 | else: status and message have been taken and the acknowledge is held (3.5, $11) |

With no target on the bus the phase bits read 0 [assumed: the manual calls them live copies of
the bus lines, and a free bus drives none; measured: the guests end the same whatever they
read here, 4.3].

Data bytes a target wants are gathered into blocks of its `blockSize` and given to it whole
(`SCSITarget.write`). If it refuses a block, or is no longer there, it wants no more data and
its status byte becomes 2, CHECK CONDITION [assumed: MacXT's contract with `SCSITarget`].
Whole blocks are held back until the target has all it wants or 65,536 bytes are held, and then
go in one write; those held when the target leaves the bus are written too [MacXT].

### 3.5 Commands [manual, "Command Register", "Command Set", Table 19]

A command is the byte written to register 3: bits 6–0 the code, bit 7 "DMA". A command with
bit 7 set first loads the transfer counter from the transfer count (0 means 65,536) and clears
terminal count. Terminal count is set whenever the counter is counted down to 0.

Codes $02 and $03 act at once, whatever else is going on. Any other command written while a
command is still executing (a DMA transfer under way, a selection not yet answered or timed
out) stops the machine: `Unsupported.overlap`. [The manual holds a second command back until
the first is done and stacks their interrupts; measured: no guest writes one, 4.1.]

Otherwise the command register takes the byte, and then:

| Code | Name | What happens |
|---|---|---|
| $00 | NOP | nothing |
| $01 | Flush FIFO | the FIFO is emptied |
| $02 | Reset chip | 3.8 |
| $03 | Reset SCSI bus | 3.8 |
| $07 | — | nothing ["Command Code 7 … will not generate an illegal command"] |
| $41, $42 | Select without / with ATN | bit 7 clear only; 3.7 |
| $44 | Enable selection | nothing: no other initiator is on this bus |
| $10 | Transfer information | below |
| $11 | Initiator command complete | bit 7 clear, phase status: the status byte and then a 0 (COMMAND COMPLETE) go into the FIFO, the phase becomes message in, the command register is cleared; interrupt: function complete |
| $12 | Message accepted | bit 7 clear, phase message in: the target leaves the bus (3.4 forgets it), the command register is cleared; interrupt: disconnect |
| $18 | Transfer pad | bit 7 set, phase data in: min(counter, bytes the target has left) bytes are taken from the target and dropped, and the counter counted down by as many. Phase data out: while the counter is not 0 and the target wants data, a 0 byte goes to the target and the counter counts down. Then "end of a transfer" below |

Transfer information ($10):
- bit 7 set, phase data in or data out: a DMA transfer starts executing (3.9) and ends as
  "end of a transfer" below.
- bit 7 clear, phase data in: one byte goes from the target into the FIFO; then "end of a
  transfer" [manual: without DMA every byte received is an interrupt].

End of a transfer [manual, "Transfer Information"]: if the target's phase is no longer the
one the transfer was in, the command register is cleared; interrupt: bus service.

State rules [manual, "Command Register" bits 6–0]:
- $40–$46 while a target is on the bus: **illegal command**.
- $10, $11, $12, $18, $1A, $1B while no target is on the bus: **illegal command**.
- $20–$2F (the target state's commands; the chip here is never a target) and every code not
  named in this section: **illegal command**.

Illegal command: the command register is cleared; interrupt: illegal command.

Everything else stops the machine with `Unsupported.command`: $04, $40, $43, $45, $46; $41 or
$42 with bit 7 set; $1A, $1B; and $10, $11, $12, $18 in a phase or with a bit 7 not listed
above. These are commands of the manual's that no guest was seen to give (4.1); the module
does not guess at them.

### 3.6 Interrupts [manual, "Status Register", "Interrupt Register", "Sequence Step"]

Interrupt register bits: 7 SCSI reset, 6 illegal command, 5 disconnect, 4 bus service,
3 function complete. An interrupt ORs its bits into the register and asserts the chip's
interrupt, which reaches the board's interrupt word only while bit 5 of the board's control
register is set (3.10).

Reading register 5 returns the bits. If the interrupt is asserted the read also releases it,
clears the bits, clears gross error and clears the sequence step. Terminal count is not
cleared.

The sequence step is 4 after an answered selection (3.7) and 0 otherwise.

### 3.7 Selection [manual, "Select with ATN Sequence", Tables 8 and 9, "Time-Out"]

The sequence step becomes 0. The target is the one at the destination ID.

**Nobody there** (no target at that ID, or the ID is the chip's own [assumed]): the command
executes for time-out × 8192 ÷ 5 microseconds (`selectionRemaining`), then the command
register is cleared; interrupt: disconnect. A time-out of 0 ends at once. The FIFO is left as
it is. `advanceMicrosecond` counts one microsecond and ends the selection at 0;
`pass(quietMicroseconds:)` counts several and is only called for less than what remains.
The manual's time-out is register value × 8192 × clock conversion factor clock periods; the
factor is chosen for the clock, one unit to 5 MHz, so the factor falls out [manual for the
formula; measured: the kernels write the manual's 250 ms value, $99, with factor 4 on the
non-turbo boards and factor 5 on the turbo boards, 4.2].

**Answered**: the FIFO's bytes are taken and the FIFO is empty. With ATN ($42) the first byte
is the message: bit 7 must be set (IDENTIFY), else the machine stops (`Unsupported.message`);
its bits 2–0 are the logical unit, which replaces bits 7–5 of the second command byte
[assumed: how `SCSITarget` learns the unit]. The remaining bytes are the command, which the
target executes. The target is now on the bus (3.4); the sequence step is 4; the command
register is cleared; interrupt: function complete and bus service.

### 3.8 Resets

**Reset chip** ($02), and the reset bit of the board's control register (3.10) [manual, "Reset
Chip"]: the target is forgotten, an executing command ends, the FIFO is emptied, and the
command register, the interrupt register and its assertion, gross error, terminal count, the
sequence step and both configuration registers become 0. No NOP is needed afterwards
[measured: the kernels give none after the board's reset bit, 4.3].

**Reset SCSI bus** ($03) [manual, "Reset SCSI Bus", "Bus Initiated Reset"]: every target is
reset (`SCSITarget.reset`), the target on the bus is forgotten, an executing command ends, the
command register is cleared. If bit 6 of configuration 1 is clear: interrupt: SCSI reset. If
it is set, nothing is left in the interrupt register [measured, 4.3: this is the one place
where the manual's sentence, taken literally, stops NeXT's kernel].

**The board's reset** (`reset(interrupts:)`): everything of the module as `init` leaves it,
the board's two registers included, with the same targets, each reset; the board's interrupt
bit is cleared.

### 3.9 DMA transfers

While a DMA transfer executes, the board's SCSI DMA channel moves the bytes:

- `dmaIn()` — for a transfer in data in, while bit 4 of the board's control register is set,
  the counter is not 0 and the target has bytes left: the target's next byte, and the counter
  counts down. Otherwise nil.
- `dmaOut(byte)` — for a transfer in data out, while the counter is not 0 and the target wants
  data: the byte goes to the target, the counter counts down, true. Otherwise false. (The
  board calls it only while `dmaEnabled`.)
- `dmaIn(atMost:)` and `dmaOut(_:count:)` — the same, up to sixteen bytes in one call: as many
  as calls for single bytes would have moved, and how many that was [MacXT].
- `dmaPassed` — called after the channel's turn: a transfer whose counter is 0, or whose
  target is no longer in the transfer's phase, is over: "end of a transfer", 3.5.
- `dmaSending` — a transfer in data out is executing. `dmaEnabled` — bit 4 of the board's
  control register. `dmaIdle` — no DMA transfer is executing and no flush has been asked for.

The FIFO takes no part in a DMA transfer [assumed; measured: the guests flush it before every
transfer and read 0 bytes in it after, 4.1].

### 3.10 The board's two registers [NetBSD `espreg.h`]

**$20, control.** Read back as written. Bit 5: the chip's interrupt reaches the board (on a
write the board's bit is set if the chip's interrupt is asserted and bit 5 is written 1, and
cleared otherwise). Bit 4: DMA mode (3.9). Bit 2: a write with it set asks for the DMA
channel to be flushed to memory; `takeFlushRequest()` answers whether that was asked since it
was last called. Bit 1: a write with it set resets the chip (3.8). Bits 7, 6, 3 and 0 (clock,
direction, chip type) are stored and have no effect.

**$21, state.** Read back as written; 0 at power-on; nothing else [measured: only the
non-turbo ROM reads it, stores the byte and never looks at it, 4.3].

---

## Part 4 — Evidence

Measured on MacXT in December 2026: every access to the registers and to the SCSI DMA channel
was logged for NeXTSTEP 3.3 and OPENSTEP 4.2 starting from the hard disk on the four boards
(ROM Rev 2.5 v66 on the NeXTcube and NeXTstation Color, Rev 3.3 v74 on the two turbo boards;
600 million instructions each); the machine was then run with single rules changed, comparing
the registers and the picture at the end.

### 4.1 What the guests use

- **Addresses**: registers 0–9 and 11, $20 and $21, at $02014000 (the non-turbo ROM and
  kernels through the device-space mirror at $02114000). No other address of the block, and
  registers 10 and 12–15 never.
- **Commands**: $00, $01, $02, $03, $11, $12, $42, $44, $80, $90, $98, and $FF once (the ROM's
  test of an illegal command). Nothing else.
- **A SCSI command**, every time: flush, destination, FIFO ← IDENTIFY ($80) and the command
  bytes, $42; interrupt; flush; the DMA channel and the count are set up; $00, $90; the
  board's control register ← DMA mode on; interrupt; registers 1 and 0 are read for what was
  not moved (and register 7 after a write: 0); flush, $11; interrupt; register 7 (2) and
  register 2 twice; $12; interrupt; $44.
- **An interrupt**, every time: register 4, register 6, register 5, in that order.
- `$90` is given in data in and data out only; `$98` in data in only (three to six times a
  start, 256 bytes at a time, after a transfer that ended on its count with data left).
- No command is written while another is executing, none while an interrupt is unread, and
  the FIFO is not written during a transfer.

### 4.2 The ROM's test and the kernels' set-up

NeXT's "System Test Error Codes" (on the NeXTSTEP 3.3 disk) list the SCSI Channel Tests:
61 FIFO count doesn't match the number of characters loaded; 62 FIFO doesn't contain the data
that was loaded; 63 FIFO count doesn't match the number of characters left; 64 FIFO flush
command failed; 65 can't load counter with test pattern; 66 … with inversed test pattern;
67 configuration register failed; 68 SCSI controller doesn't generate interrupt on illegal
command. Both ROMs do, in this order: control ← $82, $80; $02, $00; five bytes 0–4 into the
FIFO, register 7 (5), register 2 twice (0, 1), register 7 (3); the resets again, $01,
register 7 (0); count ← $55 $55, $80, registers 1 and 0 ($55); the same with $AA; register 8
← 0…$FF, each read back; register 8 ← 0, register 5; $FF, register 5 ($40). Then configuration
2 ← $0F, read back.

The ROM, and later each kernel, then writes: configuration 1 ← $57, clock conversion ← 4
(non-turbo) or 5 (turbo), time-out ← $99, synchronous offset ← 0, period ← 5, and $03. The ROM
reads register 5 twice after the $03 and writes configuration 1 ← $17; the kernel goes
straight on to its first selection. $99 is the manual's own example of 250 ms ("at 25 MHz, the register value that gives a
250 ms time-out period is 153"), which holds for factor 5 at 25 MHz and factor 4 at 20 MHz
alike: 3.7's rule.

### 4.3 Rules tried both ways

Each was run on all eight starts; "same" means the same registers and the same picture after
600 million instructions.

| Rule | Tried | Result |
|---|---|---|
| Register $21 | toggling bits 7–6 after each DMA burst (as before) against a plain stored byte | same. The non-turbo ROM reads it once a DMA read, between writing $B8 and $BC to the control register, into its own state (Rev 2.5 v66 at $0100A8F6) and never uses the byte; the kernels and the turbo ROM do not read it |
| Sequence step after an interrupt is read | left at 4 (as before) against cleared | same. Cleared is the manual's; NetBSD's driver notes the same of the chip |
| Phase bits with the bus free | 3 after a time-out (as before) against 0 | same |
| Bus reset with reporting off | nothing noted (as before) against bit 7 left in the interrupt register without an interrupt, the manual's "set … regardless" taken literally | **not the same**: the kernel resets the bus with reporting off and selects without reading the interrupt register; the selection's interrupt then reads $98, the kernel takes it for a bus reset, resets again, and never gets past its first selection. Nothing is noted |
| Chip reset and the chip's own ID | ID kept (as before) against configuration 1 cleared whole | same. Cleared is the manual's; the kernels write configuration 1 after every reset |
| Commands after "reset chip" | held off until a NOP (as before) against accepted at once | same. The ROM and the kernels follow $02 with $00 themselves, and give no NOP after the board's reset bit |
| Selection time-out | × factor ÷ 20 (as before: 313 ms on the turbo boards) against ÷ 5 (250 ms on all) | the non-turbo boards same. The turbo boards reach the same screens 1.1 s of guest time sooner: with the old figure put back they are the same to the register, and with the new one the pictures at 1000 million instructions differ from the old ones in 0, 15, 19 and 28 pixels of one small spot |

### 4.4 Checks made of this module

- The ROM's test replayed write for write: `espPassesTheROMsChipTest`.
- All eight starts as in 4.3. Also, each against the module as it was before, with the same
  registers and picture at 700 million instructions (the two on turbo boards with the old
  time-out figure put back): NeXTSTEP 3.3 with a CD-ROM image in the drive and with the drive
  empty; OPENSTEP 4.2 on the turbo colour board with a CD-ROM image; starting from the CD-ROM
  image on the NeXTcube and the NeXTcube Turbo; the NeXTdimension board; a floppy disk
  inserted, both systems.
- With the network on, NeXTSTEP 3.3 serves the same NetInfo calls on the four boards (129,
  129, 126, 126) and OPENSTEP 4.2 on the NeXTcube (185).
- OPENSTEP 4.2 from the hard disk, 600 million instructions: 47.2 million a second against
  44.9 before.

---

## Part 5 — Tests

| Test | What it fixes |
|---|---|
| `espRegistersAreSixteenAndTheBoardsTwo` | 3.1. |
| `espPassesTheROMsChipTest` | 4.2: codes 61–68 and configuration 2. |
| `espFIFOHoldsSixteenAndTheSeventeenthReplacesTheLast` | 3.3; gross error cleared only by reading an asserted interrupt. |
| `espSelectionOfAnAbsentTargetTimesOut` | 3.7: the time, a time-out of 0, the chip's own ID, the resets. |
| `espReadCommandThroughTheDMAChannel` | 4.1's SCSI command for a read: every status, step and interrupt value on the way. |
| `espTransferEndsWhenTheTargetChangesPhase` | A count larger than the data: no terminal count, the counter's remainder. |
| `espTransferPadDropsWhatIsLeft` | A count smaller than the data, then $98. |
| `espTransferWithoutDMAIsAByteAnInterrupt` | $10. |
| `espWriteCommandThroughTheDMAChannel` | Data out by DMA and by pad; a block refused. |
| `espBusResetInterruptsUnlessToldNotTo` | 3.8. |
| `espCommandsOfTheWrongStateAreIllegalAndTheRestStop` | 3.5's state rules, the commands that stop, overlap, a message that is no IDENTIFY. |
| `espIdentifyNamesTheUnit` | 3.7; $41. |
| `espBoardRegistersGateResetAndFlush` | 3.10; the board's reset. |
| `espFIFOBenchmark` | Opt-in (`MACXT_ESP_FIFO_BENCHMARK=1`). |

`ESPPartsTests.swift`: the FIFO's order round its end, the legality of all 128 codes, data in
lines against single bytes, a write refused in the middle of a line.

The module on the bus, with the DMA controller: `Tests/MacXTTests/ESPTests.swift`,
`ESPTargetTests.swift`, `ESPSelectionTimingTests.swift`, `SCSIDMATests.swift`,
`SCSIWriteTests.swift`.

## Part 6 — Not modelled

The chip as a target, and reselection; a second command behind one still executing; parity;
synchronous transfer; the test register; transfer information for status and message phases,
and without DMA for data out; the FIFO's part in DMA transfers; the time a command takes,
other than an unanswered selection; the plain 53C90, which no board MacXT builds has.
