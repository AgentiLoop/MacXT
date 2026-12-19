# NeXTPrinterInterface — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTPrinterInterface` of `Packages/MacXTBoard`: the interface of a NeXT
board to a NeXT laser printer, at `$0200F000`, with no printer connected.

No manual for the interface is held. This document replaces the specification that was taken
from the earlier code. Its rules come from NeXT's kernel and from what was measured:

- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk, read under the names of its
  own symbol table: `lpr_send`, `lpr_csr_and`, `lpr_csr_or` — the entry points of the
  monitor's `mon_send`, `mon_csr_and` and `mon_csr_or` with this address, so the interface is
  a second one of the kind NeXTKMS describes — and the printer driver's `np_probe`,
  `np_attach`, `np_power_on`, `np_power_off`, `np_send`, `np_recv`, `np_getgpi`,
  `np_dev_intr`.
- **[measured]** Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTPrinterInterface/Printer.swift` | The value type `Printer`. |
| `Tests/NeXTPrinterInterfaceTests/PrinterTests.swift` | Part 5. |

## Part 2 — Public interface

```
public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible { case dataByte(UInt32) }
    public init()
    public static func register(_ address: UInt32) -> UInt32?
    public mutating func reset()
    public func readByte(_ register: UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: UInt32) throws
    public mutating func writeData(_ value: UInt32)
}
```

`register` answers the offset 0–7 for `$0200F000`–`$0200F007` and nil for any other address.
`writeData` is a long written at offset 4.

## Part 3 — Behaviour

What NeXT's driver does with each byte, and what the module does with no printer there:

| Offset | NeXT's driver | Here |
|---|---|---|
| 0 | the DMA side: bit 5 an underrun and bit 1 an overrun, each cleared by a written 1 (`np_dev_intr`: `lpr_csr_or($20)`, `lpr_csr_or(2)`) | reads 0; writes are taken and not kept (no transfer is ever started) |
| 1 | bit 7 the printer's power (`np_power_on` sets it, `np_power_off` clears it); bit 2 a word has been received; bit 1 one was lost, cleared by a written 1 (`np_recv`) | bit 7 is kept; bits 2 and 1 never show |
| 2 | bit 1 the line to the printer is on (`np_attach` clears it, `np_power_on` clears and sets it); bits 5 and 4 the line is busy sending (`lpr_send` waits while both are set); bit 3 a word is coming in (`np_recv` waits while it is set) | bit 1 is kept; the others read 0 |
| 3 | written: the command of the next data long (`lpr_send`). Read: the command of the word received (`np_recv`) | writes are taken; reads 0 |
| 4–7 | written as a long: the data, sent with the command. Read as a long: the data received | a long is taken and reaches no printer; reads 0. A byte write is refused (`Unsupported.dataByte`): the driver writes the long |

`np_probe` reads byte 3 through a read that survives a bus error and takes the interface for
present if it is answered: the bytes are there on every board.

No interrupt is raised (the interface's is bit 11 of the interrupt status, `I_PRINTER`): with
no printer no word arrives and no transfer runs.

`reset()`: both kept bits clear.

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every read and write of the interface with its value and
every command with its data. Runs: both ROMs at their monitor, NeXTSTEP 3.3 and OPENSTEP 4.2
to the Workspace on the four boards. Raw logs and NeXT's routines as disassembled:
`~/Documents/MacXT-provenance/evidence/i8`.

### 4.1 What the guests do

- The ROMs do not touch the interface.
- OPENSTEP 4.2: the probe's read of byte 3, and `np_attach` clearing bit 1 of byte 2.
- NeXTSTEP 3.3 does that, and then its printer daemon opens the printer (`np_power_on`):
  byte 2 bit 1 cleared and set, byte 1 bit 7 set; command `$FF` with `$FFFFFFFF`; command 4
  with 0 (the printer's general-purpose inputs are asked for) and some 120 reads of the first
  long, looking for a word with command `$C4`; none comes, so byte 1 bit 7 and byte 2 bit 1
  are cleared again and the open fails. 513 accesses in the run on a NeXTcube.
- Only offsets 0 to 3 are read and written, and the long at 4 written. The line's loopback
  (bit 0 of byte 2) is never set.

### 4.2 One rule at a time

| Changed | Outcome |
|---|---|
| nothing done with a data long, and only the eight bytes at `$0200F000` answered, instead of every sixteen bytes up to `$0200FFFF` | same pictures and the same accesses in six runs |

### 4.3 The earlier model and this one

Gone: the answers the earlier module gave to commands `$C4`, `$E7`, `$0F` and its refusal of
`$07` while the line was looped back, with the received command and data, the "data" and
"overrun" bits and the interrupt they raised — no guest loops the line back; the DMA
side's kept and cleared bits; the reset of every register when bit 1 of byte 2 was cleared;
bit 0 of byte 2; the low bits of byte 1; a byte written to the data register taken as four;
the repeats of the registers.

Compared with the earlier module, final code, 16 runs (the monitor and both systems on the
four boards, both systems with a NeXTdimension on the two cubes): the same picture pixel for
pixel but for the minute of the clock in one, and the same number of accesses to the
interface in every one.

### 4.4 Assumed

- That the bits of byte 0 and of byte 1 below bit 7 read 0 with no printer.
- That a command sent with the line off goes nowhere just as one sent with it on.

## Part 5 — Tests

`PrinterTests.swift`: the eight addresses; the driver's `np_attach` and `np_power_on` as it
runs them, with `lpr_send`'s and `np_recv`'s own conditions, finding no printer; what is kept
and what is not, the refusal of a byte for the data register, `reset`.

The interface on the machine's bus is tested in the root `Tests/MacXTTests/PrinterTests.swift`.

## Part 6 — Not modelled

- A printer: the words it sends, its DMA channel's use, the interface's interrupt.
- The line's timing and its loopback.
- Bytes 8 to 11: the kernel's bus error routine sets twelve bytes apart at this address as it
  does at the monitor's, but the printer driver uses eight.
