# NeXTADB — Clean Room II specification

| | |
|---|---|
| Module | `NeXTADB` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTADB/Sources/NeXTADB/`) |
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

Turbo NeXT boards contain an Apple Desktop Bus controller in the TMC's address page. NeXT
keyboards and mice of that era do not use it (they talk to the board through its own
keyboard/mouse interface), so no ADB device is ever present. The ROM and kernel still probe
the controller; the model answers like a bus on which nothing replies.

## 3. Public interface (fixed)

```swift
public struct ADB {
    public static let interrupt: UInt32   // == 0x0000_2000 (shared with the turbo video interrupt)
    public init()
    public static func contains(_ address: UInt32) -> Bool
    public func readLong(_ register: UInt32) -> UInt32?
    public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool
}
```

## 4. Programming model

### 4.1 Decode

`contains(address)` is true for $02208000–$022080FF and false elsewhere. The host passes the
offset inside the page (a multiple of 4, $00–$FC) as `register`. Only 32-bit accesses exist;
a nil read or a false write is reported by the host as a bus error.

### 4.2 Register map

All registers are 32 bits and start at 0.

| Offset | Register | Read | Write |
|---|---|---|---|
| $00 | interrupt status | yes | write 1s to clear those bits |
| $08 | interrupt mask | yes | replace |
| $10 | interrupt set | no (nil) | OR the value into interrupt status |
| $18 | configuration | yes | replace |
| $20 | control | no (nil) | run commands (4.4) |
| $28 | bus status | yes | no (false) |
| $30 | command | yes | replace |
| $38 | bit count | yes | keeps bits 6–0 of the value |
| $80 | data 0 | yes | replace |
| $88 | data 1 | yes | replace |
| anything else | — | nil | false, nothing changes |

Reads never change anything.

Interrupt-status bits: $01 reject, $04 access done, $08 bus reset done.
Bus-status bits: $02 service request, $04 timeout, $08 data pending, $10 resetting,
$20 accessing, $40 polling.

### 4.3 Updating the interrupt line

After a successful write to $00, $08 or $10, and after a control write that raised at least
one cause, the line is recomputed: `interrupt` is set in `interrupts` when interrupt status
AND mask is non-zero, cleared otherwise. Other successful writes leave `interrupts` alone.
Other bits of `interrupts` never change. A write that returns false leaves `interrupts` alone.

### 4.4 Control commands (offset $20)

Raising a cause means OR-ing it into interrupt status — except that while bus status shows
polling, the "access done" cause is dropped.

The bits of the written value are acted on in this order (the order matters because each can
change polling):
1. $08 bus reset: polling stops; raise "bus reset done".
2. $04 send command: if the bus is resetting, polling or accessing, raise "reject".
   Otherwise the transaction times out because nobody answers: bus status loses data pending
   and service request and gains timeout; raise "access done". Either way a cause was raised.
3. $02: polling stops.
4. $01 start polling: if the bus is resetting or accessing and not polling, raise "reject".
   Starting polling never actually sets the polling bit. **[compat]** (said to be broken on
   the real chip.)

Nothing in the model ever sets resetting, accessing or polling, so in practice step 2 always
times out and step 4 never rejects. They are part of the definition anyway. **[compat]**

## 5. How MacXT uses it

Turbo boards only. The board checks `contains` before handing the address to the TMC,
passes `address & $FC` as the register, turns nil/false into bus errors, and treats byte and
word accesses to the page as bus errors itself.

## 6. Test vectors

`interrupts` starts at $0F0F_0000 (bits other than $2000 must be unchanged).

| # | Steps | Expected |
|---|---|---|
| 1 | `contains` $02208000, $022080FC, $022080FF | true |
| 2 | `contains` $02207FFF, $02208100, $02200000 | false |
| 3 | fresh: read $00 $08 $18 $28 $30 $38 $80 $88 | 0 each |
| 4 | read $10, $20, $04, $40, $FC | nil each |
| 5 | write $28 (status) | false; nothing changes |
| 6 | write $04 or $FC | false |
| 7 | write $FFFF_FFFF to $38 | true; reads $7F |
| 8 | write $04 to control ($20), mask 0 | true; status $04; int status $04; `interrupt` clear |
| 9 | mask ← $04 then control $04 | `interrupt` set |
| 10 | after 9 write $04 to $00 | int status 0; `interrupt` clear |
| 11 | write $08 to $10 with mask $08 | int status $08; `interrupt` set |
| 12 | control $0C (bus reset + send), mask 0 | int status $0C; status $04 |
| 13 | control $01 | true; int status unchanged (0); `interrupt` untouched |
| 14 | write $1234 to $80 and $5678 to $88 | read back $1234, $5678; `interrupt` untouched |
| 15 | mask $FF; write $01 to $10 (line set); host clears `interrupt` itself; write 7 to $18 | `interrupt` stays clear (a configuration write does not recompute the line) |

## 7. Not modelled

Real ADB devices and transactions, polling, service requests, bit timing.
