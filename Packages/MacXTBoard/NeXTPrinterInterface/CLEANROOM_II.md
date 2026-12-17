# NeXTPrinterInterface — Clean Room II specification

| | |
|---|---|
| Module | `NeXTPrinterInterface` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTPrinterInterface/Sources/NeXTPrinterInterface/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document. Do not open the module's current sources, its git history
   or Clean Room I.
2. Only section 3 is fixed word for word. Storage, helpers, file layout and internal names
   are yours; do not try to reconstruct the earlier layout.
3. Section 6 is the acceptance test, together with the package tests, a differential run
   against the checkpoint build and the five headless boots.
4. **[compat]** marks emulator policy rather than documented hardware. Reproduce it.

## 2. What the device is

The NeXT CPU board drives the NeXT 400 dpi laser printer over a serial link with its own
DMA. MacXT never attaches a printer. What it models is just enough for the ROM's self-test,
which puts the link into loopback and checks that commands and data come back with the
right status and interrupt.

## 3. Public interface (fixed)

```swift
public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataRequest
        public var description: String   // "Unimplemented printer DMA data request"
    }
    public static let interrupt: UInt32  // == 0x0000_0800
    public static func register(_ address: UInt32) -> UInt32?
    public init()
    public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws
    public mutating func reset(interrupts: inout UInt32)
}
```

Only the `interrupt` bit of `interrupts` is ever changed. `readByte`/`writeByte` are called
with register numbers 0–7.

## 4. Programming model

### 4.1 Decode

The interface occupies $0200F000 up to (not including) $02010000. Within each 16 bytes,
offsets 0–7 are the registers and 8–15 are not decoded. `register(address)` returns
`address & $F` for a decoded address, otherwise nil.

### 4.2 Registers

| Reg | Read | Write |
|---|---|---|
| 0 | DMA status/control | DMA status/control (4.4) |
| 1 | printer status/control | printer status/control (4.4) |
| 2 | transmit control | transmit control (4.4) |
| 3 | status of the last command answered | command byte (stored separately; never reads back here) |
| 4–7 | 32-bit data register, big-endian (4 = bits 31–24, 7 = bits 7–0) | sends a data word (4.4) |

Bits that matter:

| Register | Bit | Name |
|---|---|---|
| DMA (0) | $80, $08 | written directly by software |
| DMA (0) | $40 | out request |
| DMA (0) | $20 | out underrun |
| DMA (0) | $04 | in request |
| DMA (0) | $02 | in overrun |
| printer (1) | $08 | interrupt |
| printer (1) | $04 | data available |
| printer (1) | $02 | data overrun |
| transmit (2) | $02 | transmitter enabled |
| transmit (2) | $01 | loopback |

Everything starts at 0: all registers, the command and the data word.

### 4.3 The interrupt line

"Something to report" means: printer register has data available or data overrun, or the
DMA register has out underrun or in overrun. Whenever the module re-checks the line:
- something to report → printer interrupt bit set and `interrupt` set;
- otherwise → printer interrupt bit cleared and `interrupt` cleared.
Events that raise the line (4.4, answered commands) set both bits unconditionally.

### 4.4 Behaviour

**Reading** registers 0–3 has no side effect. Reading any of 4–7 clears "data available",
re-checks the line, then returns the byte of the data word.

**Writing register 0**: bits $80 and $08 take the written values; every other bit keeps its
state. Then: a written $20 clears out underrun and out request; a written $02 clears in
overrun and in request (write-one-to-clear acknowledges). Re-check the line.

**Writing register 1**: the register takes the whole value (including a power bit that
switches on no printer). If the value has $02, data overrun and data available are both
cleared. Re-check the line.

**Writing register 2**: the register keeps bits 1–0 of the value (higher bits read 0). If
the transmitter was enabled before this write and the new value turns it off, the whole
interface is reset as by `reset(interrupts:)`. **[compat]**

**Writing register 3** stores the command. Register 3's readable status is unchanged.

**Writing a byte to 4–7** sends a data word made of that byte in all four positions
(e.g. $A5 → $A5A5A5A5). Errors from sending propagate.

**Sending a data word (`writeData`)**: unless both enable and loopback are set, the word goes
to the (absent) printer and nothing happens. In loopback, by the stored command:

| Command | Effect |
|---|---|
| $C4 (general-purpose input), $E7 (copyright message) | status register (3) := the command; data word := the word sent; if data available was already set, set data overrun, otherwise set data available; raise the line. |
| $07 (data request) | throw `Unsupported.dataRequest`, nothing changes. A looped data request would start printer DMA, which is not modelled. |
| $0F (out underrun) | status register := the command; set DMA out underrun; raise the line. |
| anything else | nothing. |

**`reset(interrupts:)`**: every register, the command and the data word return to 0, and
`interrupt` is cleared.

## 5. How MacXT uses it

`BoardRegisters` decodes with `register(_:)`. Byte accesses go to `readByte`/`writeByte`;
an aligned long write to $0200F004 goes to `writeData`. A thrown `dataRequest` stops the
machine with its description. Board reset calls `reset`.

## 6. Test vectors

`interrupts` starts at $F0F0_0000; bits other than $800 must be unchanged. "Loopback on" =
write $03 to register 2.

| # | Steps | Expected |
|---|---|---|
| 1 | `register` $0200F000, $0200F007, $0200FFF3 | 0, 7, 3 |
| 2 | `register` $0200F008, $0200F00F, $0200EFFF, $02010000 | nil each |
| 3 | fresh: read 0–7 | all 0 |
| 4 | write $C4 to 3; write $12345678 with `writeData` (loopback off) | nothing changes; reg 3 reads 0 |
| 5 | loopback on; write $C4 to 3; `writeData($12345678)` | reg 3 = $C4; reg 1 = $0C; interrupt set |
| 6 | after 5 read register 5 | $34; reg 1 then reads $00 (data available and the interrupt bit both cleared); `interrupt` clear |
| 7 | after 5 `writeData($9ABCDEF0)` again | reg 1 = $0E (overrun); data bytes $9A $BC $DE $F0 |
| 8 | after 7 write $02 to reg 1 | reg 1 = $00; interrupt clear |
| 9 | loopback on; write $E7 to 3; write byte $A5 to reg 6 | data word $A5A5A5A5; reg 3 = $E7 |
| 10 | loopback on; command $07; `writeData(1)` | throws `dataRequest`; description "Unimplemented printer DMA data request" |
| 11 | loopback on; command $0F; `writeData(0)` | reg 3 = $0F; reg 0 = $20; reg 1 = $08; interrupt set |
| 12 | after 11 write $20 to reg 0 | reg 0 = $00; reg 1 = $00; interrupt clear |
| 13 | write $FF to reg 0 (fresh) | reg 0 = $88; interrupt clear |
| 14 | write $FF to reg 2 | reads $03 |
| 15 | after 5 write $01 to reg 2 (enable dropped) | everything 0, including the command; interrupt clear |
| 16 | loopback on; command $55; `writeData(7)` | nothing changes |

## 7. Not modelled

The printer itself, printer DMA, page data, video/print timing, and any status the printer
would report.
