# NeXTADB — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTADB` of `Packages/MacXTBoard`: the Apple Desktop Bus controller of the
turbo boards, at `$02208000`, with no device on the bus. MacXT's boards have the monitor's
keyboard and mouse (NeXTKMS); the ADB controller is there because the turbo boards' ROM and
kernels address it without asking.

No manual for the controller is held. This document replaces the specification that was taken
from the earlier code. Its rules come from NeXT's own code, which is the same routine for
routine in two places, and from what was measured:

- **[ROM]** the Rev 3.3 v74 ROM, `$0100C1B4`–`$0100C5xx`: the start of the bus (`$0100C1B4`),
  the poll (`$0100C2C2`, `$0100C398`), the reset (`$0100C458`), the send (`$0100C482`), the
  talk (`$0100C4FA`).
- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk, read under the names of its
  own symbol table: `adb_initialize`, `adb_talk`, `adb_listen`, `adb_poll_keyboard`,
  `adb_watchdog`, and the routines they call (`$04016D80` the reset, `$0407A0BC` the send).
- **[measured]** Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTADB/ADB.swift` | The value type `ADB`. |
| `Tests/NeXTADBTests/ADBTests.swift` | Part 5. |

## Part 2 — Public interface

```
public struct ADB {
    public enum Unsupported: Error, CustomStringConvertible { case control(UInt32), byteWrite(UInt32) }
    public init()
    public static func register(_ address: UInt32) -> UInt32?
    public func longRead(_ register: UInt32) -> UInt32
    public mutating func writeLong(_ value: UInt32, register: UInt32) throws
}
```

`register` answers a register's offset for any address inside one of the nine longs of 3.1 and
nil for every other address. The machine maps the module on a turbo board only, reads bytes as
lanes of `longRead`, writes whole longs, and refuses a byte write with
`Unsupported.byteWrite` (every guest writes longs).

## Part 3 — Behaviour

### 3.1 Registers

Longs, by offset from `$02208000` [ROM and kernel: the addresses they use; measured: no other]:

| Offset | What NeXT's code does with it |
|---|---|
| `$00` events | reads it; writes it back to itself, or writes 8 or 4, to clear: a written 1 clears a bit. Bit 3: a bus reset is done. Bit 2: a command is done |
| `$08` mask | writes 0 |
| `$18` configuration | writes 0, and 3 while it polls a keyboard |
| `$20` control | writes 8 (reset the bus), 4 (send the command), `$10` (after it has looked at the events and the status) |
| `$28` status | reads it after a command: bit 3 a device answered, bit 1 a device asks for service, bit 5 the bus is busy |
| `$30` command | writes the ADB command byte |
| `$38` bit count | writes the number of data bits to send (bytes × 8), 0 for none; after an answer reads the number received |
| `$80`, `$88` data | the first four bytes and the next four, written before a send and read after an answer |

### 3.2 With no device on the bus

- A write of the control register with bit 3 sets bit 3 of the events; with bit 2, bit 2 of
  the events: the command went out [ROM and kernel: after either they wait for the bit, with
  no limit, and clear it]. Bit 4 is accepted. Any other bit is refused with
  `Unsupported.control`: no guest was seen to set one.
- A write of the events clears the bits written 1.
- The events read as they stand. Every other register reads 0: no device answered, none asks
  for service, the bus is not busy, nothing was received [ROM and kernel: with bit 3 of the
  status clear a talk has found no device].
- Writes of the mask, the configuration, the command, the bit count and the data are taken
  and not kept: nothing reads them back, and there is no device for them to reach
  [measured: the guests read only the events and the status].

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every read and write of the controller with its value.
Runs: the Rev 3.3 ROM at its monitor and NeXTSTEP 3.3 and OPENSTEP 4.2 to the Workspace, on
the NeXTcube Turbo and the NeXTstation Turbo Color (the other boards' software never touches
the addresses). Raw logs and NeXT's routines as disassembled:
`~/Documents/MacXT-provenance/evidence/i8`.

### 4.1 What the guests do

The ROM, and each kernel again: configuration 0, mask 0; events written back, control 8, a
wait for events bit 3, 8 written to the events; then for each address from 1 to 7 the command
"talk, register 3" (`$1F`, `$2F` … `$7F`), bit count 0, control 4, a wait for events bit 2, 4
written to the events, the status read. No address answers, so nothing more is sent to the
bus but, from the kernel, `$10` to the control register and 0 to the configuration at
intervals (`adb_watchdog`; 1,204 and 604 times in a NeXTSTEP run). The mask is never written
with anything but 0: the controller's interrupt is never let through.

### 4.2 One rule at a time

| Changed | Outcome |
|---|---|
| events bit 2 not set after a send | the ROM waits for it without end (387 million reads in the run) |

### 4.3 The earlier model and this one

Gone: the interrupt to the CPU (the earlier module raised bit 13 of the interrupt status for
events let through by the mask; no guest sets the mask, and nothing held says which line the
controller drives); the status register's bits 6 to 4 and the conditions built on them (a
send refused while they were set, a poll that reported a failure); bit 2 of the status after
a send; the write to offset `$10` that set events; the registers kept and read back; bus
errors for the offsets between the registers, which are now the machine's to answer (it
answers them as before).

Compared with the earlier module, final code, on the turbo boards: the monitor, NeXTSTEP and
OPENSTEP give the same picture pixel for pixel and the same number of accesses to the
controller (125 at the monitor, 2,028 in a NeXTSTEP start on the NeXTstation Turbo Color).

### 4.4 Assumed

- That the registers the software only writes read 0.
- That a reset and a send report at once; the software waits however long it takes.

## Part 5 — Tests

`ADBTests.swift`: the nine registers' addresses; the bus reset as `adb_initialize` makes it; a
talk to each address, unanswered; a listen with data, the poll's `$10` and the configuration;
reset and send together; control bits no software sets.

The controller on a turbo board's bus is tested in the root
`Tests/MacXTTests/TurboBoardTests.swift`.

## Part 6 — Not modelled

- ADB devices, and with them everything the status and the data registers would carry.
- The controller's interrupt and its mask.
- The keyboard's NMI through the memory controller's register at `$02200020`
  (`adb_force_NMI`), which belongs to NeXTTurboMemoryController.
