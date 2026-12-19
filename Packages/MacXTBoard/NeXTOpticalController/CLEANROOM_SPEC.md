# NeXTOpticalController — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTOpticalController` of `Packages/MacXTBoard`: the optical storage
processor of a NeXT CPU board, with no optical drive attached.

This document replaces the specification that was taken from the earlier code. Nothing in it
comes from that code or from another emulator: every rule below is tied to something a guest
was seen to do, in "Evidence" (Part 4). No NeXT or Canon manual for the chip is held. A rule
that no measurement settles is marked **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant. `$` marks hexadecimal.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTOpticalController/Optical.swift` | The protocol `OpticalDMA` and the value type `OpticalController`: 23 byte registers and a store for one block. |
| `Tests/NeXTOpticalControllerTests/OpticalTests.swift` | Part 5. |

It depends on `OpticalECC` (MacXTChips) for a block's check bytes.

## Part 2 — Public interface

```
public protocol OpticalDMA {
    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8]
    mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int
}

public struct OpticalController {
    public static let registerCount = 23
    public private(set) var wantsService: Bool
    public init()
    public static func register(_ address: UInt32) -> Int?
    public mutating func reset()
    public func readByte(_ register: Int) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: Int)
    public mutating func channelChanged()
    public mutating func service<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32)
}
```

- `opticalBytes` gives up to `count` bytes of main memory, in order, and fewer or none when the
  optical DMA channel is not enabled or has no more to give. `opticalStore` puts bytes into
  main memory and answers how many the channel took. `interrupts` is the board's interrupt
  status word, for the channel's own interrupt; the controller never changes it.
- `register(address)` is the address minus $02012000 when that is 0 to 22, otherwise nil.

## Part 3 — Behaviour

### 3.1 Registers

Twenty-three byte registers, all 0 after `init()` and `reset()`. A register reads what was
last written to it **[assumed]**, with these exceptions:

| Register | Name here | Read | Write |
|---|---|---|---|
| 4 | status | bit 3: the last command is done | each bit written as 1 is cleared; nothing else |
| 7 | command | what was written | stored, then 3.2 |
| 11 | corrected | bytes put right in the last block that came in with check bytes (3.3); 255 at most | stored |

Register 6 is the mode: bit 6 keeps a block between memory and the store; bit 5 says that
memory's side of it is the block with its check bytes. No other bit of any register has an
effect.

### 3.2 Commands

A write to register 7 drops any command that is waiting and then, only if bit 6 of the mode is
set at that moment:

- bit 6 of the value set: **fill**. The store is to be filled from memory with 1296 bytes if
  mode bit 5 is set, otherwise with 1024.
- else bit 7 set: **empty**. The store's block is to go to memory: as it is (1024 bytes) if
  mode bit 5 is set, otherwise with its check bytes (1296 bytes, `ReedSolomon.checked`).
- else: nothing waits.

With mode bit 6 clear nothing waits either: the block's other end would be a drive, and there
is none. `wantsService` becomes true when a command starts to wait.

### 3.3 Moving the block

`service` clears `wantsService` and moves as much of the waiting command's block as the
channel allows: a fill asks `opticalBytes` for the bytes still missing, an empty offers
`opticalStore` the bytes not yet taken. If the block is not complete the command goes on
waiting. `channelChanged()` — called when a register of the optical DMA channel is written —
sets `wantsService` again if a command waits.

When the block is complete:

- a fill of 1024 bytes: the store's block is those bytes;
- a fill of 1296 bytes: the store's block is `ReedSolomon.plain(fromChecked:)` of them, and
  register 11 is the number of bytes that changed (255 at most);
- then, for either command: status bit 3 is set and nothing waits.

The store's block is 1024 zero bytes until the first fill **[assumed]**.

### 3.4 What the machine does with it

Reads and writes of $02012000–$02012016 go to `readByte` and `writeByte` on every board. After
a write to a register of the optical DMA channel the machine calls `channelChanged()`.
While `wantsService` is true the machine calls `service` with the DMA controller and main
memory at the next instruction's device tick. A board reset calls `reset()`.

---

## Part 4 — Evidence

Measured on MacXT in December 2026 by logging every access to the 23 registers and to the
optical DMA channel, on the four boards, with ROM Rev 2.5 v66 (NeXTcube, NeXTstation Color) and
Rev 3.3 v74 (the two turbo boards), starting NeXTSTEP 3.3 and OPENSTEP 4.2 for 600 million
instructions; by running with parts left out; and by reading the two ROMs' own code for the one
routine that uses the store.

### 4.1 Who uses it

| Board | ROM | Kernel (both systems) |
|---|---|---|
| NeXTcube | writes 1 and 0 to register 4; then the block test of 4.2; then $FC, 0, 0 to registers 4, 5, 7 | reads register 7 once (0, as last written); writes registers 4–7, 12–14, 16–22; reads register 4 some 65,000 times, always 0 |
| NeXTstation Color | writes 1, 0 to register 4; $FC, 0, 0 to 4, 5, 7 | nothing (OPENSTEP: $FC, 0, 0 once more) |
| NeXTcube Turbo | writes $88 to register 0, four times | nothing |
| NeXTstation Turbo Color | nothing | nothing |

**The turbo boards do not use the block store.** Both ROMs call their block test only when the
monitor's machine type is 0 or 2 (Rev 3.3 v74 at $01005B38, Rev 2.5 v66 at $01004776). NetBSD's
`nextrom.h` names the field (`mg_machine_type`) and its values: `NeXT_CUBE` 0, `NeXT_X15` 2,
`NeXT_WARP9C` 3, `NeXT_TURBO_MONO` 4, `NeXT_TURBO_COLOR` 5, `NeXT_CUBE_TURBO` 8. With
every read answered 0 and every write dropped, the six starts on the other three boards end
with the same registers and picture; on the NeXTcube the ROM's test stops at its first step.

No guest was seen to read a register other than 4, 7 and 11, to write bit 1 of register 4, or
to enable an interrupt for status bit 3 while a block moved.

### 4.2 The ROM's block test

NeXT's appendix "System Test Error Codes" (in the system administration documentation on the
NeXTSTEP 3.3 disk; Release 3.3, 1994) lists it as the MO Drive ECC Tests:

| Code | Meaning |
|---|---|
| 81 | DMA transfer of raw data to ECC failed. |
| 82 | DMA read of encoded data from the ECC failed. |
| 83 | DMA transfer of corrupted data back to ECC failed. |
| 84 | ECC error count is incorrect. |
| 85 | DMA transfer of corrected data from ECC failed. |
| 86 | ECC corrected data isn't correct. |

The routine (Rev 2.5 v66 at $0100381A; Rev 3.3 v74 has the same at $01004F12) fills 1024 bytes
of memory with 0, 1, 2 … and then does this. "Channel" is the optical DMA channel: control
register at $02000050, next and limit at $02004050 and $02004054.

1. Registers 16–22 := $35, 0, 0, $33, $44, $35, $33. Register 6 := 0; 4 := $FC; 5 := 0;
   6 := $40.
2. Channel: control := $300000, 0, 0; next := the 1024 bytes, limit := next + 1024.
   **Register 7 := $40.** Only then channel control := $10000 (enable). Poll register 4 for
   bit 3, 200,000 times at most → else code 81.
3. Channel: control := $340000, 0, $40000; next := a second buffer, limit := next + 1296;
   control := $50000. Register 4 := $FC; **7 := $80.** Poll for bit 3 → else code 82.
4. It damages the 1296 bytes: single bytes at 1, 50, 100, 200, 777, 890, 1111 and 1290, and
   the 32 bytes from 533 to 564.
5. Channel as in 2 with the 1296 bytes. Register 4 := $FC; 6 := $60; **7 := $40.** Poll for
   bit 3 → else code 83. Register 11 must read 36 → else code 84.
6. Channel as in 3 with a third buffer of 1024 bytes. Register 4 := $FC; **7 := $80.** Poll for
   bit 3 → else code 85. The 1024 bytes must equal the first → else code 86.
7. Channel control := $300000, $340000.

What each rule of Part 3 rests on:

| Rule | From |
|---|---|
| Command $40 fills from memory, $80 empties to memory | steps 2, 3, 5, 6: the channel's direction and the buffer it is given |
| Mode bit 5: 1296 bytes in and 1024 out; clear: 1024 in and 1296 out | the limits the ROM sets with register 6 at $40 and at $60 |
| A command waits for the channel | step 2 gives the command before it enables the channel |
| Status bit 3 when the block has moved; cleared by writing $FC | the polls; a bit left from the command before would end the next poll at once |
| Register 11 after a fill with check bytes | step 5 |
| The count and the mending | steps 5, 6; `OpticalECC`'s specification says what they settle of the check bytes |

**[assumed]**, because the test does not settle it: that the commands do nothing with mode
bit 6 clear (the ROM sets it in both of its modes, the kernel never gives a command); that a
write-1 clears single bits of register 4 rather than all of it; that a new command drops a
waiting one; how long a block takes (it moves as soon as the channel allows: the ROM only
bounds the time from above).

### 4.3 Checks made of this module

- Replayed register write for register write by `opticalPassesTheROMsBlockTest` (this module)
  and, through the bus and the DMA controller, by `opticalBlockTestOfTheROMPasses`
  (`Tests/MacXTTests/OpticalWindowTests.swift`).
- The NeXTcube's ROM passes its test with NeXTSTEP 3.3 and OPENSTEP 4.2 and both systems start
  to the same picture as before (600 and 900 million instructions; with the NeXTdimension
  board, NeXTSTEP 3.3 at 1200 and 1500 million and OPENSTEP 4.2 at 900 million). The cube's registers at a fixed instruction count differ
  from before, because the test now takes less guest time. The other three boards end with the
  same registers and picture.

---

## Part 5 — Tests

| Test | What it fixes |
|---|---|
| `opticalRegistersAreTwentyThreeBytesAtTheirAddress` | `register(_:)`. |
| `opticalRegistersGiveBackWhatWasWritten` | The values the kernel and the turbo ROM write; status stays 0 with no command; reset. |
| `opticalPassesTheROMsBlockTest` | 4.2 with the ROM's values, damage included: the command that waits for the channel, 1296 bytes out, count 36, the block back. |
| `opticalBlockMovesInAsManyPiecesAsTheChannelGives` | A block moved in two pieces each way; `channelChanged`. |
| `opticalCommandsDoNothingWithoutTheStoreOnlyBit` | Mode bit 6; a command of 0 drops a waiting one. |

## Part 6 — Not modelled

A drive and everything a drive does (the kernel finds none because status stays 0); an
interrupt of the controller's own; any effect of registers other than 4, 6, 7 and 11; time
taken by a block; errors other than a count.
