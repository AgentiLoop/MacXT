# NeXTDMA — Clean Room II specification

| | |
|---|---|
| Module | `NeXTDMA` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTDMA/Sources/NeXTDMA/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the files are organised, and what things are called inside them are yours to choose.
   Do not try to guess the earlier layout. (Section 3.2 lists the few internal names the
   package tests reach through `@testable import`; they are fixed too.)
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the device is

The NeXT CPU board has one integrated DMA controller (Fujitsu MB610313) serving twelve
channels: SCSI (shared with the floppy controller on later boards), sound out, the
magneto-optical disk, sound in, printer, serial (SCC), DSP, Ethernet transmit and receive,
video, and a memory-to-memory pair. Each channel has a control/status register and a set of
32-bit pointers: *next* (where the next byte goes), *limit* (where the buffer ends), and a
second buffer *start*/*stop* that the channel switches to by itself when the first one is used
up ("chaining"), so the driver can keep a transfer running without gaps. Some channels also
have a block of *saved* pointers that the hardware fills in at packet boundaries, and an
*initial* alias of *next* used to start a buffer at an odd offset inside a 16-byte line.
Transfers on the wide channels go through internal 16-byte burst buffers, which is why the
SCSI and optical paths care about alignment and leave residual bytes.

In the emulator the controller is a value type with no clock. Devices call into it when they
have or want data; it moves bytes between them and the guest RAM array, updates pointers and
status, and sets interrupt bits in the host's interrupt-status word.

Main memory is the `ram` array; DMA address A refers to `ram[A − $04000000]`. An address
range is **in RAM** when it starts at or above $04000000 and ends at or before `ram.count`
bytes past it. Anything else is a bus error for the channel (4.4).

## 3. Public interface (fixed)

```swift
import Intel82077             // FloppyDMA
import MB8795Ethernet         // EthernetDMA
import NeXTKMS                // SoundOutputDMA
import NeXTOpticalController  // OpticalDMA, OpticalController.Buffer

public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA {
    public enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive, unalignedOptical, unalignedSCSI
        public var description: String { get }
        // memoryToMemory           → "Unimplemented DMA memory-to-memory transfer"
        // unalignedEthernetReceive → "Unimplemented unaligned Ethernet receive DMA buffer"
        // unalignedOptical         → "Unimplemented unaligned optical DMA buffer"
        // unalignedSCSI            → "Unimplemented unaligned SCSI DMA buffer"
    }

    public enum Register { case csr, saved(Int), current(Int), initial }

    public static let ramBase: UInt32 = 0x0400_0000
    public static var scsiInterrupt: UInt32 { get }          // 0x0400_0000

    public var turbo = false
    public private(set) var ethernetSavedNibble: UInt8 = 0
    public var ethernetStarted = false
    public var scsiBurstsPerService = 1

    public init()

    public static func register(at address: UInt32) -> (channel: Int, register: Register)?
    public func readLong(channel: Int, register: Register) -> UInt32
    public mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws
    public mutating func reset()

    // Ethernet (EthernetDMA)
    public var transmitBusException: Bool { get }
    public var ethernetReceiveArmed: Bool { get }
    public var ethernetSavedLimit: UInt32 { get }
    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool,
                                         ram: inout [UInt8], interrupts: inout UInt32) throws

    // Optical (OpticalDMA)
    public mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws
    public mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws

    // Sound out (SoundOutputDMA)
    public mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>

    // DSP, SCC, video
    public var dspReady: Bool { get }
    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8],
                                 interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool)
    public var sccTransmitReady: Bool { get }
    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8?
    public mutating func videoRetrace(interrupts: inout UInt32)

    // SCSI and floppy (FloppyDMA)
    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool
    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool
    public var scsiIdle: Bool { get }
    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws
    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}
```

### 3.1 Out-of-domain input **[compat]**

`channel` must be 0…11 and the index in `.saved(i)`/`.current(i)` 0…3. Anything else traps
(the process stops). `readLong`/`writeLong` accept every register kind on every channel, even
ones `register(at:)` never returns (for example `.saved` on channel 2); those are plain storage.

### 3.2 Internal names used by the package tests (fixed)

The tests use `@testable import NeXTDMA` and reach the SCSI burst buffer directly:

```swift
struct SCSIBurst {
    init()
    var offset: Int            // bytes the first burst skips (0…15)
    var ready: Bool            // a whole burst is waiting to move
    var toMemory: Bool         // SCSI direction from the last CSR write
    var count: Int { get }     // bytes queued
    var isEmpty: Bool { get }
    var first: UInt8? { get }  // oldest queued byte
    var fill: Int { get }      // offset + count
    mutating func restart(offset: Int)          // empty, offset := offset, ready := false (toMemory kept)
    mutating func settleIfEmpty()               // if empty: restart(offset: 0)
    mutating func append(_ byte: UInt8)
    mutating func appendWord(_ ram: [UInt8], at: Int)          // queue ram[at..<at+4]
    mutating func pad(to n: Int)                // append zeros until count ≥ n
    mutating func removeFirst() -> UInt8
    mutating func moveWord(into ram: inout [UInt8], at: Int)  // dequeue 4 bytes into ram[at..<at+4]
}
// in DMAController:
var scsi: SCSIBurst
```

The queue is a FIFO of unlimited logical length for the purposes of these tests (they never
queue more than 32 bytes); copies of a `DMAController` or `SCSIBurst` are independent values.

## 4. Programming model

### 4.1 Channels and register addresses

Registers are 32-bit and live at physical $02000000…$0201FFFF. `register(at:)` returns nil
unless the address is in that range and a multiple of 4. It then takes
offset = (address − $02000000) with bit 12 cleared (so $02005010 aliases $02004010; bit 16 is
**not** ignored, and nothing at or above offset $4400 decodes), and looks the offset up in this
table. Blank cells do not exist and decode to nil.

| Ch | Use | CSR | saved 0–3 | current 0–3 | initial | Interrupt bit |
|---|---|---|---|---|---|---|
| 0 | SCSI / floppy | $0010 | $4000–$400C | $4010–$401C | $4210 | $0400_0000 |
| 1 | sound out | $0040 | $4030–$403C | $4040–$404C | $4240 | $0080_0000 |
| 2 | optical | $0050 | | $4050–$405C | $4250 | $0200_0000 |
| 3 | sound in | $0080 | $4070–$407C | $4080–$408C | $4280 | $0040_0000 |
| 4 | printer | $0090 | | $4090–$409C | $4290 | $0100_0000 |
| 5 | SCC | $00C0 | | $40C0–$40CC | | $0020_0000 |
| 6 | DSP | $00D0 | | $40D0–$40DC | $42D0 | $0010_0000 |
| 7 | Ethernet transmit | $0110 | $4100–$410C | $4110–$411C | $4310 | $1000_0000 |
| 8 | Ethernet receive | $0150 | $4140–$414C | $4150–$415C | $4350 | $0800_0000 |
| 9 | video | $0180 | | $4180–$418C | | $0000_0020 |
| 10 | memory-to-memory, first | $01C0 | | $41C0–$41CC | $43C0 | $0004_0000 |
| 11 | memory-to-memory, second | $01D0 | | $41D0–$41DC | $43D0 | $0008_0000 |

`current(0…3)` are *next*, *limit*, *start*, *stop*. `saved(0…3)` are four more words of
storage; the controller itself writes `saved(0)` (Ethernet buffer start) and `saved(1)`
(Ethernet receive end). Channels 3 and 4 have registers only; no data path uses them.

Reading: `.csr` gives the status word (4.2); `.saved(i)`/`.current(i)` give the stored word;
`.initial` gives *next*. Writing `.saved`/`.current` stores the word. Writing `.initial` sets
*next*, and on channel 0 also empties the SCSI burst buffer and sets its offset to
value AND 15 (ready cleared). Pointers are never changed by any reset.

### 4.2 Status word

| Bit | Name | Meaning |
|---|---|---|
| $0100_0000 | enable | channel running |
| $0200_0000 | chain | a second buffer (start/stop) is armed |
| $0800_0000 | complete | a buffer ended (or the channel faulted) |
| $1000_0000 | bus error | the channel touched an address outside RAM |

No other bit is ever set.

### 4.3 Writing the CSR (commands)

Command bits in the written word:

| Bit | Command |
|---|---|
| $0001_0000 | set enable |
| $0002_0000 | arm chain |
| $0004_0000 | direction: device → memory (meaningful on channels 0 and 5 only) |
| $0008_0000 | clear complete |
| $0010_0000 | reset channel |
| $0020_0000 (non-turbo) / $0080_0000 (turbo) | initialise buffer |

Effects of one write, in an order that matters only where stated:
1. Channel 0: the SCSI direction becomes "to memory" if $0004_0000 is set, else "from
   memory"; with initialise-buffer the burst buffer is emptied with offset 0. Channel 5: the
   SCC direction is recorded the same way.
2. Reset channel clears enable, chain and complete. **[compat]** It does not clear bus error;
   only `reset()` does.
3. Initialise buffer on channel 2 empties the optical burst buffer (4.8).
4. Arm chain sets chain.
5. Set enable sets enable — except on a non-turbo board, channels 10/11 refuse when *next*
   equals *limit*.
6. Clear complete removes complete, but on a non-turbo board only if the channel is enabled
   after steps 2–5. **[compat]** On turbo it always works.
7. Any CSR write to channel 7 or 8 sets `ethernetStarted` (the host clears it).
8. If complete is now clear, the channel's interrupt bit is cleared in `interrupts`; if
   complete is still set the interrupt bit is left as it was.
9. Non-turbo only: if this write had set enable on channel 10 or 11 and both 10 and 11 are now
   enabled, throw `memoryToMemory` (the state changes above stay).

### 4.4 Common end-of-buffer and fault rules

**End of buffer** (applied where the paths below say so): if *next* equals *limit*, complete
is set and then either the chain is taken (*next* := *start*, *limit* := *stop*, chain cleared,
enable stays) or, without chain, enable is cleared. Afterwards, whenever complete is set — new
or left over from earlier — the channel's interrupt bit is set. **[compat]** A channel
re-enabled without clearing complete therefore raises its interrupt again at each check.

**Bus error**: enable cleared, complete and bus error set. A bus error by itself does not touch
`interrupts`; the paths below say when the end-of-buffer check follows.

**`reset()`** (board reset): every status word becomes 0; the sound-out "buffer handed out"
memory is forgotten; the SCSI burst buffer is emptied with offset 0 and both SCSI and SCC
directions become "from memory". Pointers, saved words, the optical burst buffer,
`ethernetSavedNibble`, `ethernetStarted`, `turbo` and `scsiBurstsPerService` are kept.

### 4.5 Sound out (channel 1)

`soundOut` returns the RAM index range of the next block of samples:
1. If the previous call handed out a block, that block is now considered played: forget it,
   and if the channel is enabled apply the end-of-buffer rule.
2. Not enabled → `0..<0`.
3. *next* and *limit* are rounded down to multiples of 4 (stored back).
4. *next* ≥ *limit* → `0..<0`.
5. n = min(*limit* − *next*, 2048). If [next, next+n) is not in RAM → bus error, `0..<0`.
6. *next* += n; remember that a block is out; return the range.

So the completion interrupt of the last block arrives one call later, when the interface asks
for more.

### 4.6 DSP (channel 6) and SCC (channel 5)

`dspReady` = enabled and *next* < *limit*.
`dspByte(b, toMemory:)`: if not ready → (0, false). If *next* is not in RAM → bus error,
(0, false). Otherwise, to memory: store b, result byte 0; from memory: result byte is the RAM
byte. *next* += 1. If *next* now equals *limit*, apply end of buffer and report
`blockEnd` true; otherwise false.

`sccTransmitReady` = enabled, SCC direction "from memory", and *next* < *limit*.
`sccTransmitByte`: not ready → nil. *next* not in RAM → bus error, nil. Otherwise read the
byte, *next* += 1, apply end of buffer (always, see 4.4), return the byte.

### 4.7 Video (channel 9)

`videoRetrace`: only if channel 9's *limit* is exactly $000000EA (the value NeXTSTEP's driver
programs): set complete and the interrupt bit $0000_0020. Otherwise nothing. Enable plays no
part.

### 4.8 Optical (channel 2)

The channel has its own 16-byte burst buffer, independent of SCSI's, with a fill level and a
count of bytes still to deliver. Both directions first check: not enabled → return at once
(no other effect); *limit* not a multiple of 16 or *next* not a multiple of 4 → throw
`unalignedOptical`. Both finish with the end-of-buffer rule. Data moves in whole 16-byte
bursts only.

**Memory → buffer (`opticalRead`).** While *next* < *limit*: top the burst buffer up to 16
bytes, 4 at a time from RAM at *next* (*next* += 4 each; a word not in RAM → bus error and
stop everything); if it did not reach 16, stop. Then hand its bytes, oldest first, to the
`Buffer` at `data[size]`, `size` += 1, until the burst is empty or `size == limit`. If bytes
remain in the burst, stop (they are delivered first next time). Otherwise empty it and loop.

**Buffer → memory (`opticalWrite`).** While *next* ≤ *limit* (note: also when equal): take
bytes from the `Buffer` (from `data[limit − size]`, `size` −= 1) into the burst until it holds
16 or the `Buffer` is empty; if it is not full, stop (the partial burst waits for more bytes).
Then write it to RAM 4 bytes at a time at *next* (*next* += 4; out of RAM → bus error, stop
everything) while *next* < *limit*. If any of it is left unwritten, stop; otherwise empty it
and loop. **[compat]** Because of the "≤", once *next* has reached *limit* a call still takes
up to 16 bytes out of the `Buffer` into the burst buffer, where they stay.

### 4.9 Ethernet (channels 7 and 8)

Both paths end the same way ("finish"): set complete; on a fault also set bus error and clear
enable; otherwise without chain clear enable, with chain take it (as 4.4) and, on turbo only,
copy the new *next* into `saved(0)`. The channel's interrupt bit is then set unconditionally.

**`ethernetTransmit(into:ram:)`** — appends the next piece of a frame to `buffer`:
- not enabled → nil, nothing else;
- the effective limit is *limit* AND $3FFF_FFFF; bit 31 of the raw *limit* marks the end of
  the frame;
- if `buffer` is empty, `saved(0)` := *next*;
- wanted = effective limit − *next* (0 if the limit is below *next*); the amount actually
  copied is the least of wanted, the RAM bytes from *next* to the end of RAM (0 if *next* is
  not in RAM), and 65 536 − `buffer.count` (not below 0);
- those bytes are appended; *next* += copied;
- fault = (limit below *next*) or (copied ≠ wanted); finish;
- returns true when there was no fault and raw *limit* bit 31 is set, otherwise false.

**`ethernetReceive(packet, position:, endOfChain:)`** — stores the next piece of a packet:
- not enabled → return;
- *next* or *limit* not a multiple of 16 → throw `unalignedEthernetReceive`;
- remember whether chain was armed on entry;
- if `position` is 0, `saved(0)` := *next*;
- wanted = min(*limit* − *next*, packet.count − position) (0 if limit below next); copied =
  min(wanted, RAM bytes from *next*); copy `packet[position ..< position+copied]` to RAM at
  *next*; `position` += copied; *next* += copied;
- fault as for transmit;
- if no fault and the packet is now complete: `saved(1)` := the end address; on turbo also
  `ethernetSavedNibble` := end AND 15 and, if chain was **not** armed on entry, *next* :=
  min(*limit*, (end AND NOT 15) + 16) (rounded up to the next line, adding 16 even when end is
  already aligned); then if `endOfChain`, *next* |= $4000_0000;
- finish. (With chain armed, finish replaces *next* with *start*, so the $4000_0000 mark is
  only visible on an unchained buffer.)

`ethernetReceiveArmed` = channel 8 has both enable and chain. `ethernetSavedLimit` = channel 8
`saved(1)`. `transmitBusException` = channel 7 has bus error.

### 4.10 SCSI and floppy (channel 0)

The burst buffer (3.2) queues bytes between the device and memory. Its *offset* makes the first
burst after an `.initial` write shorter: a burst is complete when offset + queued = 16.
"Settle" means: if the queue is empty, restart with offset 0 and not ready.

Alignment check (where stated): *next* must be a multiple of 4 and *limit* of 16, else throw
`unalignedSCSI`.

**Storing queued words to memory** (used by receive and floppy-in): if at least 4 bytes are
queued and *next* < *limit*, move n = min(queued rounded down to 4, *limit* − *next*) bytes to
RAM at *next* and advance *next* by n. If that whole range is not in RAM, move word by word
instead until a word would leave RAM (bus error, then the end-of-buffer rule) or the limit or
the queue runs out — so every whole word that fits is stored and *next* stops at the first
failing address.

**`scsiReceive(nextByte:)`** — device → memory. Returns whether any burst became complete.
- Unless enabled and direction "to memory": return false (no alignment check).
- Alignment check.
- Then up to `scsiBurstsPerService` times: if no burst is ready, pull bytes from `nextByte`
  until offset + queued = 16 or it returns nil; reaching 16 marks the burst ready and counts as
  "filled". If a burst is ready, store queued words, then settle. Note whether *next* equals
  *limit*, apply end of buffer, and go round again only if this round filled a burst, the limit
  was not reached, the queue is empty, and the channel is still enabled, still "to memory"
  and still aligned (the check may throw).

**`scsiSend(accept:)`** — memory → device. Returns whether any burst became complete.
- Not enabled → false. Alignment check.
- Up to `scsiBurstsPerService` times: if no burst is ready, load words from RAM at *next*
  (*next* += 4 each) while *next* < *limit* and offset + queued < 16 (a word out of RAM → bus
  error, stop loading); reaching 16 makes it ready ("filled"). If ready, offer bytes oldest
  first to `accept` until it returns false or the queue is empty; then settle. Note whether
  *next* equals *limit*, apply end of buffer, and continue only if filled, limit not reached,
  queue empty and still enabled.
- A disabled channel returns false at once, so a ready burst left over when the limit
  disabled the channel is offered again only after software re-enables it.

**`scsiIdle`** = true if the channel is not enabled; otherwise true only when the queue is
empty, no burst is ready, complete is clear, *next* ≠ *limit*, and both pointers are aligned.

**`scsiFlush`** — the SCSI chip has finished and the residue must reach memory.
- Turbo: only when enabled and "to memory". Up to 16 times, while *next* < *limit*: write the
  oldest queued byte, or 0 when the queue is empty, to RAM at *next* (out of RAM → bus error,
  stop), *next* += 1. Then settle and apply end of buffer. (Byte granular, pads with zeros to
  16 bytes.)
- Non-turbo: only when enabled, "to memory", aligned (the check may throw) and *next* <
  *limit*. Pad the queue with zeros to at least 4 bytes and store **one** word (out of RAM →
  bus error and end of buffer). Then settle and apply end of buffer. Further residue needs
  further flushes. **[compat]**
- When the conditions are not met nothing at all happens.

**`floppyToMemory(nextByte:)`** — not enabled → return. Alignment check. Then while enabled:
if no burst is ready, pull until 16 bytes are queued (*offset* is not used here) or the source
is dry; fewer than 16 → stop; else ready. Store queued words. If bytes remain queued, stop;
else mark not ready and repeat. Finally apply end of buffer. **[compat]** Reaching the limit
does not stop the loop by itself: one more 16-byte burst is pulled from the source and stays
queued.

**`floppyFromMemory(accept:)`** — returns at once unless enabled or a burst is ready. Alignment
check (also when only a leftover burst remains). While (enabled and *next* < *limit*) or a
burst is ready: if none is ready, load words while *next* < *limit* and fewer than 16 queued
(out of RAM → bus error, stop loading); fewer than 16 → stop; else ready. Offer bytes to
`accept`; if any remain, stop; else mark not ready and repeat. Finally apply end of buffer.
A leftover burst is still offered after the channel was disabled by its limit.

## 5. How MacXT uses it

`BoardRegisters` owns one `DMAController` and sets `turbo` from the machine model. 32-bit bus
writes in device space go first to `register(at:)`/`writeLong`; reads to `readLong` (on turbo,
offset $4050 with bit 12 ignored reads `ethernetSavedLimit` instead). `NeXTBus` sets
`scsiBurstsPerService` to the Super Charger's burst size ÷ 16 (1, 64 or 128).

Per device: the SCSI service calls `scsiFlush` when the ESP asks, then `scsiSend` or
`scsiReceive`, and uses `scsiIdle` for its quiet-time decision; the floppy controller, MB8795
Ethernet, KMS sound and the optical controller call the protocol methods; the DSP board uses
`dspReady`/`dspByte`; the SCC path uses `sccTransmitReady`/`sccTransmitByte`; on monochrome
non-turbo boards the retrace calls `videoRetrace`; the Ethernet pacing reads and clears
`ethernetStarted` and gives `ethernetSavedNibble` to the Ethernet chip's register reads.
A board reset calls `reset()`. Thrown `Unsupported` errors stop emulation with their text.

## 6. Test vectors

R = $04000000. "csr v" = write v to the channel's CSR. `interrupts` starts at 0 unless given.

| # | Steps | Expected |
|---|---|---|
| 1 | `register(at:)` $02000010, $02004010, $02004000, $02004210, $02005010, $0200404C, $02000050, $02004070 | (0,csr), (0,current 0), (0,saved 0), (0,initial), (0,current 0), (1,current 3), (2,csr), (3,saved 0) |
| 2 | `register(at:)` $02000011, $02020000, $020042C0, $02004170, $02010010, $02004400, $02000060 | nil each |
| 3 | ch 0: csr $0003_0000, read csr; csr $0010_0000, read csr | $0300_0000; $0000_0000 |
| 4 | ch 0: current(0) ← R+$1000, current(1) ← R+$2000; read current(1), initial | R+$2000, R+$1000 |
| 5 | non-turbo, `interrupts` $4000_0000, ram[1]=$77: ch 6 next R, limit R+2, csr $0001_0000; `dspByte($11, toMemory: true)`, `dspByte($22, toMemory: false)`, `dspByte($33, toMemory: true)` | (0,false), ($77,true), (0,false); ram[0]=$11; csr $0800_0000; `interrupts` $4010_0000; next R+2 |
| 6 | after 5: csr $0008_0000; then csr $0001_0000 | csr stays $0800_0000, `interrupts` $4010_0000; then csr $0900_0000 |
| 7 | as 5 on turbo, then csr $0008_0000; csr $0001_0000 | csr $0000_0000, `interrupts` $4000_0000; then $0100_0000 |
| 8 | ch 6 next R, limit R+1, start R+8, stop R+10, csr $0003_0000; one `dspByte` to memory | (0,true); csr $0900_0000; interrupt $0010_0000; next R+8, limit R+10 |
| 9 | after 8: csr $0008_0000; next R+100, limit R+200 (16-byte RAM); `dspByte` | csr $0100_0000, `interrupts` 0; then (0,false), csr $1800_0000, `interrupts` 0 |
| 10 | after 9: csr $0010_0000; csr $0001_0000; then `reset()` | $1000_0000; $1100_0000; then csr 0 and next still R+100 |
| 11 | RAM bytes 0…63 = index. ch 7 next R+8, limit (R+12)\|$8000_0000, csr $0001_0000; transmit into empty buffer; transmit again | `ethernetStarted` true; first → true, buffer [8,9,10,11], csr $0800_0000, `interrupts` $1000_0000, saved(0) R+8, next R+12; second → nil |
| 12 | same RAM; ch 7 next R+60, limit R+70, enable; buffer [1,2]; transmit | false; buffer [1,2,60,61,62,63]; csr $1800_0000; next R+64; saved(0) 0; `transmitBusException` |
| 13 | 64-byte RAM; ch 8 next R, limit R+32, start R+48, stop R+64; csr $0001_0000 (non-turbo); receive bytes 1…20 at position 0, `endOfChain` true | position 20; csr $0800_0000; next $4400_0014; saved(0) R; saved(1) R+$14; nibble 0; `interrupts` $0800_0000; armed false |
| 14 | as 13 with csr $0003_0000 | armed true before; csr $0900_0000; next R+$30, limit R+$40; saved(0) R |
| 15 | as 13 on turbo | next $4400_0020; nibble 4; saved(1) R+$14 |
| 16 | as 14 on turbo | next R+$30; saved(0) R+$30; nibble 4 |
| 17 | ch 8 next R, limit R+16, enable; receive 20 bytes from position 0 | position 16; csr $0800_0000; next R+16 |
| 18 | ch 8 next R+4, limit R+16, enable; receive | throws "Unimplemented unaligned Ethernet receive DMA buffer" |
| 19 | 4096-byte RAM; ch 1 next R+2, limit R+$C03, enable; `soundOut` ×4 | 0..<2048, 2048..<3072, 0..<0, 0..<0; csr $0800_0000; `interrupts` $0080_0000 (set by the third call); next = limit = R+$C00 |
| 20 | ch 1 next R+$F00, limit R+$1100, enable; `soundOut` | 0..<0; csr $1800_0000; `interrupts` 0 |
| 21 | RAM [5,6,7]; ch 5 next R, limit R+2, enable; ready; byte; byte; ready | true; 5 (`interrupts` 0); 6 (`interrupts` $0020_0000); false; csr $0800_0000 |
| 22 | after 21: next R, csr $0001_0000; csr $0005_0000 | csr $0900_0000, interrupt kept; then `sccTransmitReady` false |
| 23 | `videoRetrace` with ch 9 limit 0; then limit $EA | nothing; then `interrupts` $20, csr $0800_0000 |
| 24 | non-turbo: ch 10 next = limit = R, csr $0001_0000 | csr 0 (refused) |
| 25 | non-turbo: ch 10 limit R+16, enable; ch 11 next R, limit R+16, enable | throws "Unimplemented DMA memory-to-memory transfer"; ch 11 csr $0100_0000. On turbo: no throw |
| 26 | 32-byte RAM of $AA; ch 0 initial R+4, limit R+32, csr $0005_0000; `scsiReceive` with 5 bytes (1…5) | false; nothing stored; next R+4; `scsiIdle` false |
| 27 | continue with source up to byte 40 | true; source used to 12; ram[4…15] = 1…12; next R+16; csr $0100_0000; `interrupts` 0 |
| 28 | continue | true; source at 28; ram[16…31] = 13…28; csr $0800_0000; `interrupts` $0400_0000 |
| 29 | continue | false |
| 30 | budget 64; ch 0 initial R, limit R+$60, csr $0005_0000; receive with a long source | true; 96 bytes taken; next R+$60; csr $0800_0000 |
| 31 | as 30 but the source has 40 bytes | true; 40 taken; next R+$20; csr $0100_0000 |
| 32 | non-turbo, RAM $AA ×64; initial R, limit R+32, csr $0005_0000; receive 6 bytes; `scsiFlush`; `scsiFlush` | after first: ram[0…3]=1,2,3,4, next R+4, csr $0100_0000, `scsiIdle` false; after second: ram[4…7]=5,6,0,0, next R+8 |
| 33 | as 32 on turbo | after first: ram[0…5]=1…6, ram[6…15]=0, next R+16, `scsiIdle` true; after second: ram[16…31]=0, next R+32 |
| 34 | RAM 0…47; initial R+8, limit R+32, csr $0001_0000; `scsiSend` accepting 5 | true; got 8…12; next R+16; `scsiIdle` false |
| 35 | continue, accepting all | false (no new burst); got now 8…15 |
| 36 | continue | true; 24 bytes in total; next R+32; csr $0800_0000; `interrupts` $0400_0000 |
| 37 | ch 0 next R+2, limit R+32, enable; `scsiSend` | throws "Unimplemented unaligned SCSI DMA buffer" |
| 38 | ch 0 initial R, limit R+32, csr $0001_0000; `floppyToMemory` with a source of 100 bytes | 48 bytes taken (16 left queued); next R+32; csr $0800_0000; `interrupts` $0400_0000; ram[32] untouched |
| 39 | RAM 0…63; initial R, limit R+32, enable; `floppyFromMemory` accepting 20; then accepting all | 20 got (last 19), next R+32, csr $0800_0000; then 32 got (last 31) |
| 40 | RAM 0…127; ch 2 next R, limit R+40 (not enabled): `opticalRead` into Buffer(limit 20) | nothing (size 0) |
| 41 | limit R+48, csr $0001_0000; `opticalRead` (limit 20); then limit 1024 | size 20, data 0…19, next R+32, csr $0100_0000; then size 48, data[16…47]=16…47, next R+48, csr $0800_0000, `interrupts` $0200_0000 |
| 42 | 64-byte RAM; ch 2 next R, limit R+32, enable; `opticalWrite` from a Buffer holding 100…139 (size = limit = 40) | buffer size 0; ram[0…31] = 100…131, ram[32…] 0; next R+32; csr $0800_0000; `interrupts` $0200_0000 |
| 43 | ch 2 next R, limit R+40, enable; `opticalRead` | throws "Unimplemented unaligned optical DMA buffer" |
| 44 | ch 2 next R, limit R+32, enable; write 10 bytes; csr $0021_0000; write 16 bytes 50…65 | first: size 0, next R; then ram[0…15] = 50…65, next R+16 |
| 45 | package test `dmaTrafficChecksumIsStable` | 100 505 600 |

## 7. Not modelled

Data paths of channels 3 (sound in), 4 (printer) and 10/11 (memory-to-memory, which throws on
non-turbo boards and only stores registers on turbo); SCC receive DMA; video DMA beyond the
retrace interrupt; bus timing and arbitration; the controller's own error status bits other
than bus error; cache coherency.
