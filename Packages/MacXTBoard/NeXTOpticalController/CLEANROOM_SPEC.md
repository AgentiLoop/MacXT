# NeXTOpticalController — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTOpticalController` of `Packages/MacXTBoard`: the optical storage
processor of a NeXT CPU board, and the optical disk drive of a NeXTcube, which the machine has
if its user wants it. Sections 3.5, 3.6 and 4.4 are about the drive and came later (22 December
2026); all else holds with and without it.

This document replaces the specification that was taken from the earlier code. Nothing in it
comes from that code or from another emulator, but for the drive (4.4): every rule below is tied
to something a guest was seen to do, in "Evidence" (Part 4). No NeXT or Canon manual for the chip is held. A rule
that no measurement settles is marked **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant. `$` marks hexadecimal.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTOpticalController/Optical.swift` | The protocol `OpticalDMA` and the value type `OpticalController`: 23 byte registers and a store for one block. |
| `Sources/NeXTOpticalController/OpticalDrive.swift` | `OpticalDrive`: orders, status, where the head is, the disk (3.5). |
| `Sources/NeXTOpticalController/DiskPass.swift` | `DiskPass`: blocks between the disk and memory (3.6). |
| `Tests/NeXTOpticalControllerTests/OpticalTests.swift`, `OpticalDriveTests.swift` | Part 5. |

It depends on `OpticalECC` (MacXTChips) for a block's check bytes and on `EmulatorMedia`
(MacXTHost) for the disk.

## Part 2 — Public interface

```
public protocol OpticalDMA {
    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8]
    mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int
}

public struct OpticalController {
    public static let registerCount = 23
    public private(set) var wantsService: Bool
    public private(set) var deadline: UInt64?          // microseconds; nil: nothing is due
    public init(drive hasDrive: Bool = false)
    public var hasDisk: Bool?                          // nil without a drive
    public var interrupts: Bool?                       // nil without a drive
    public mutating func insert(_ disk: Media?, now: UInt64)
    public static func register(_ address: UInt32) -> Int?
    public mutating func reset()
    public func readByte(_ register: Int) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64 = 0)
    public mutating func channelChanged(now: UInt64 = 0)
    public mutating func service<DMA: OpticalDMA>(now: UInt64 = 0, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32)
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
  mode bit 5 is set, otherwise with its check bytes (1296 bytes, `OpticalBlockCode.addingCheckBytes(to:)`).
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
- a fill of 1296 bytes: the store's block is `OpticalBlockCode.removingCheckBytes(correcting:)` of them, and
  register 11 is the number of bytes that changed (255 at most);
- then, for either command: status bit 3 is set and nothing waits.

The store's block is 1024 zero bytes until the first fill **[assumed]**.

### 3.5 The drive

*Registers with a drive.* 4: bit 0, the drive takes orders; bit 1, its attention; bits 2, 4, 5 and
7, how a pass ended (3.6); bit 3 also at the end of a pass that reads or verifies. Writing 1 to
bit 0 resets the drive and drops a pass. 5: which bits of 4 interrupt; the interrupt is a level.
6, bits 0-1: which drive; there is only drive 0, and with another chosen bits 0 and 1 of register
4 are 0. 7, bit 5: fetches the drive's answer into 8 and 9. 8 and 9: a word for the drive, sent by
writing 9; read, the last answer.

*Orders* are taken while the drive has none under way and no answer to be fetched:

| Order | What it does | Takes |
|---|---|---|
| $0nnn | head to track nnn, with bits 12-15 as last set | 1 ms and 18.5 us a track, so that a third of the way over the disk takes the published average of 96 ms [BYTE, November 1988; "The neXT computer", ACM, doi 10.1145/74657.74659]; 20 us for none [MacXT] |
| $A00n | bits 12-15 of the track | 20 us |
| $1000 | head to track 0 | 100 ms |
| $2000 | answer: the status | 20 us, as all below but where noted |
| $2200, $2800 and $2A00, $3F00 | answers: the track; 0; the versions, $0110 | |
| $4100, $4200 / $4300, $4400 | head ready to read, verify / write, erase | 1 ms |
| $5000 | status and attention forgotten | |
| $5200, $5300 | the disk stops, turns | 2 s to start; one still on its way up is waited for |
| $5600 | the disk is ejected | 1 s |
| $5900, $5A00 | the head follows the spiral, or keeps to its track | |
| any other | status bit 5, attention | |

Status: bit 2 a disk was loaded, 5 unknown order, 9 the disk does not turn, 13 write-protected
(set, with the attention, by $4300 and $4400), 14 no disk. An order that needs a disk raises the
attention when there is none: so the kernel learns it.

*The disk*, by `/etc/disktab`'s "Canon OMD-1": 1029 x 15 tracks of 16 blocks of 1024 bytes, 3000
turns a minute. The image has these 246,960 blocks in order, the first in track 4149; the tracks
before and after read as blank and keep nothing. A disk put in turns by itself and is loaded, with
the attention, after 2 s. Through `reset()` it stays, at rest.

*The head* is, when it follows the spiral, a track further on after each turn, wherever it was sent
and whenever it was told to follow: the kernel tells it first, and sends it to the track before the
one it wants.

### 3.6 A pass over the disk

The lower half of register 7: 1 write, 2 read, 4 erase (zeros), 8 verify (nothing is compared).
Registers 0 and 1: the track, 2: the first block in it and, above, the step from one to the next; 3:
how many, 0 for 256, counted down. If the drive is at work, the pass begins when that ends. Each
block is waited for until it has gone by; one that does not come within 4 turns ends the pass with
bit 4. A block read or written then moves through the channel. When a buffer of the channel ends
inside it, the rest waits for as long as the first part takes under the head, in which the kernel
answers the channel's interrupt with another buffer; with no buffer at all it waits for
`channelChanged`. If the next block has gone by first, the pass ends with bit 7, and register 10 is
$08. What the disk does not give or take ends it with bit 5. At the end bit 2 is set, for a read or
verify bit 3 too, and register 7 is 0.

### 3.7 What the machine does with it

Reads and writes of $02012000–$02012016 go to `readByte` and `writeByte` on every board. After
a write to a register of the optical DMA channel the machine calls `channelChanged()`.
While `wantsService` is true the machine calls `service` with the DMA controller and main
memory at the next instruction's device tick. A board reset calls `reset()`. `service` is also called
when `deadline` is reached. Only the NeXTcube that is not a Turbo can have the drive; its interrupt
is bit 13 of the interrupt status (NeXT's I_DISK).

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

One description from outside was found (24 December 2026): BYTE's article on the machine (T.
Thompson and N. Baran, "The NeXT Computer", November 1988, from p. 168) says the chip reads a
block with its check bytes from the disk into "one of two 1296-byte buffers" of fast static
memory and moves it to the second as it is checked and put right, the second being what the
system uses. The store of 3.3 is that second buffer as memory sees it; the first never shows.
The article gives no register, command or time, so the marks **[assumed]** in 3.1, 3.3 and 4.2
stay: nothing else on the chip was found (the Developer disc, the kernel's driver, the web).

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

What NEXTSTEP 3.3's kernel adds to two of these (read 24 December 2026, by its symbol table):

- *Mode bit 6.* Where the kernel has blocks go by the disk it writes register 6 with the drive's
  number and bit 7, bit 6 clear: `$80` OR the number in `_od_issue_cmd` (`$0400F9DE`) and
  `_od_drive_cmd` (`$0400FCD2`). So the bit the ROM sets for a block that goes between memory and
  the store is clear whenever a block's other end is the disk. That the two commands do nothing
  then is still assumed: nobody gives them so.
- *Register 4.* `_odintr` answers an interrupt by writing register 4 with `$FC` over a byte of
  its own (`_disr_shadow`; `$0400FEEE`–`$0400FEF8`): the six bits 7 to 2 are cleared by writing
  1, and bits 1 and 0 are kept out of it, as they are the drive's and writing 1 to bit 0 resets
  it (3.5). Whether one of the six can be cleared alone the kernel does not show; it stays
  assumed.

MacXT2's controller (`OpticalDiskController.swift`, read the same day; it gives the same ROM
routine and the kernel's `_od` routines as its sources) has four of the six marked rules of 3.1,
3.3 and here as this module has them: registers read as written but for those with a meaning of
their own, bits of register 4 cleared one by one, a new command dropping the one before, and no
time for a block. It differs in two, with no source for either: it does not look at mode bit 6,
and before the first fill its store is empty, so that an order to empty it never ends. Both stay
as they are here. It also has what this module does not model: a block that cannot be put right
sets bit 7 of register 4 and bit 0 of register 10. That bit 0 of register 10 means so is the
kernel's: `_odintr` makes it error 3 of its table, "ECC" (`$0400FFEE`–`$0400FFF4`). No guest
gives the store such a block.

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

### 4.4 The drive

What the registers, the orders and the status bits mean was worked out in MacXT2, a project of the
same owner, from the code of the ROM (Rev 2.5 v66, $0100BB44-$0100CAEE) and of NEXTSTEP 3.3's
kernel (`_od_issue_cmd`, `_od_drive_cmd`, `_od_fsm`, `_odintr`, `_od_reset`) and from
`/etc/disktab`; its `Documentation/Provenance.md` says so. This module is written anew from that,
not from its code. Chosen there or here, not known: how long orders take, the versions, the
patience of a pass, that a disk turns by itself.

Checked here on 22 December 2026 (NEXTSTEP 3.3, NeXTcube, no window):

- A trace of the kernel's first read: $5900, $4100, $A001, $0034 and then the pass for track
  $1035. So the head must go on following the spiral when it is sent to a track.
- `disk -i` on a blank disk, an 836,568 and a 2,486,813 byte file copied to it, ejected, put in again
  and compared the same, also write-protected; then nothing could be written to it.
- The whole system copied to a disk with `dump | restore` (155 MB, 9,831 files), which then started
  the machine by the boot command `od` with no hard disk, single-user and up to the Workspace.
- A disk that the ROM is asked to start from after a reset. The interpreter and the JIT give the
  same screens and the same disk, byte for byte.
- Images made by MacXT and by MacXT2 are read by both.
- The kernel keeps a map on the disk of the blocks that were ever written and answers the others
  itself, with zeros. It is brought up to date when the disk is ejected: a machine switched off
  without that leaves files that read as zeros.
- `fsck` now and then says SUMMARY INFORMATION BAD of a disk that is not. It depends on the time of
  day alone, and it says so of floppy disks at the same times.

## Part 5 — Tests

| Test | What it fixes |
|---|---|
| `opticalRegistersAreTwentyThreeBytesAtTheirAddress` | `register(_:)`. |
| `opticalRegistersGiveBackWhatWasWritten` | The values the kernel and the turbo ROM write; status stays 0 with no command; reset. |
| `opticalPassesTheROMsBlockTest` | 4.2 with the ROM's values, damage included: the command that waits for the channel, 1296 bytes out, count 36, the block back. |
| `opticalBlockMovesInAsManyPiecesAsTheChannelGives` | A block moved in two pieces each way; `channelChanged`. |
| `opticalCommandsDoNothingWithoutTheStoreOnlyBit` | Mode bit 6; a command of 0 drops a waiting one. |
| `aDiskPutInAsksToBeLookedAfter`, `ejectingAndAnEmptyDrive`, `turningIsWaitedForWhileADiskLoads` | 3.5; nothing of it without a drive. |
| `blocksAreReadAcrossTracksAndBuffers`, `blocksAreErasedWrittenAndVerified`, `aProtectedDiskIsNotWritten`, `aPassThatCannotEnd` | 3.6 on a file. |

## Part 6 — Not modelled

A second drive; a disk with faults, and so the correction of what is read; what registers 12-14 and
16-22 are for; the time the block store takes; the tracks outside the image. Without a drive: an
interrupt of the processor's own, and any effect of registers other than 4, 6, 7 and 11.
