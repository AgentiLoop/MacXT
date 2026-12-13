# NeXTDMA — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTDMA/` (library product `NeXTDMA`), the NeXT
board's Fujitsu MB610313 integrated DMA controller: twelve channels' CSR and pointer
registers, and the data movement of the channels that transfer (SCSI, floppy over the SCSI
channel, optical, Ethernet transmit/receive, sound out, DSP, SCC transmit), plus the video
channel's retrace interrupt.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTDMA/DMA.swift`, `Sources/NeXTDMA/SCSIDMA.swift`
(MacXT HEAD e5b2fc3) and the package's test file. Register addresses, CSR bits and the
interrupt bits come from NetBSD `sys/arch/next68k/include/cpu.h` and `dev/nextdmareg.h`
(CSR writes must be 32-bit). How each channel drives its device (burst order, flushing,
partial bursts) is in no manual the project holds; those behaviours are **[compat]**, held by
tests in this package or in MacXT.

Notation: bit 0 is least significant. "RAM index" of a DMA address a = a − $04000000; valid
only if 0 ≤ index < RAM length (main memory is the only DMA target). "bus-fault" a channel =
CSR := (CSR AND NOT ENABLE) OR COMPLETE OR BUSEXC.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTDMA` and test target `NeXTDMATests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `NeXTOpticalController`, `Intel82077` (package `MacXTChips`), `MB8795Ethernet` (package `MacXTChips`), `NeXTKMS`. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/NeXTDMA/DMA.swift` | 457 | `DMAController`: channel table, register decode, CSR commands, limit/chaining logic, Ethernet, optical, sound-out, DSP, SCC and video paths; forwards SCSI/floppy to `SCSIDMA`. |
| `Sources/NeXTDMA/SCSIDMA.swift` | 228 | Internal `SCSIDMA`: the SCSI channel's 16-byte burst FIFO for ESP receive/send, flush, and the floppy's use of the SCSI channel. |
| `Tests/NeXTDMATests/DMATests.swift` | 60 | Swift Testing; see Part 4. |
| `Tests/NeXTDMATests/DMABenchmarkTests.swift` | 99 | Swift Testing: traffic checksum, exhaustive register decode, opt-in benchmark; see Part 4. |

Protocols implemented (defined in the dependencies; see their specs): `EthernetDMA`
(MB8795Ethernet), `SoundOutputDMA` (NeXTKMS), `FloppyDMA` (Intel82077), `OpticalDMA`
(NeXTOpticalController).

---

## Part 2 — Public interface (must match exactly)

`public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA`

| Member | Behaviour |
|---|---|
| `init()` | All channels CSR 0, pointers 0; flags false. |
| `enum Unsupported: Error, CustomStringConvertible` | `memoryToMemory` → "Unimplemented DMA memory-to-memory transfer"; `unalignedEthernetReceive` → "Unimplemented unaligned Ethernet receive DMA buffer"; `unalignedOptical` → "Unimplemented unaligned optical DMA buffer"; `unalignedSCSI` → "Unimplemented unaligned SCSI DMA buffer". Cases have no payloads, so the enum is implicitly Equatable (a test compares the thrown value). |
| `enum Register { case csr, saved(Int), current(Int), initial }` | Pointer index 0–3 = next, limit, start, stop. |
| `static let ramBase: UInt32 = 0x0400_0000` | |
| `static var scsiInterrupt: UInt32` | $04000000 (channel 0's bit). |
| `var turbo: Bool` | Turbo-board behaviour switch (default false). |
| `var transmitBusException: Bool` | Ethernet transmit CSR has BUSEXC. |
| `private(set) var ethernetSavedNibble: UInt8` | 3.7. |
| `var ethernetStarted: Bool` | Set by any CSR write to an Ethernet channel. |
| `var ethernetReceiveArmed: Bool` | Receive CSR has both ENABLE and SUPDATE. |
| `var ethernetSavedLimit: UInt32` | Receive channel saved limit. |
| `static func register(at address: UInt32) -> (channel: Int, register: Register)?` | 3.2. |
| `func readLong(channel:, register:) -> UInt32` | 3.3. |
| `mutating func writeLong(_ value: UInt32, channel:, register:, interrupts:) throws` | 3.3. |
| `mutating func reset()` | 3.4. |
| `mutating func scsiReceive(nextByte:, ram: inout, interrupts:) throws -> Bool` | 3.10. |
| `mutating func scsiSend(accept:, ram:, interrupts:) throws -> Bool` | 3.10. |
| `var scsiIdle: Bool` | 3.10. |
| `mutating func scsiFlush(ram: inout, interrupts:) throws` | 3.10. |
| `mutating func floppyToMemory(...)`, `floppyFromMemory(...)` | 3.11. |
| `mutating func ethernetTransmit(into buffer: inout [UInt8], ram:, interrupts:) -> Bool?` | 3.7. |
| `mutating func ethernetReceive(_ packet:, position: inout Int, endOfChain: Bool, ram: inout, interrupts:) throws` | 3.7. |
| `mutating func opticalRead(into:, ram:, interrupts:) throws`, `opticalWrite(from:, ram: inout, interrupts:) throws` | 3.8. |
| `mutating func soundOut(ram:, interrupts:) -> Range<Int>` | 3.9. |
| `var dspReady: Bool`; `mutating func dspByte(_ byte:, toMemory:, ram: inout, interrupts:) -> (byte: UInt8, blockEnd: Bool)` | 3.12. |
| `var sccTransmitReady: Bool`; `mutating func sccTransmitByte(ram:, interrupts:) -> UInt8?` | 3.12. |
| `mutating func videoRetrace(interrupts:)` | 3.12. |

`interrupts` is the board's interrupt-status word.

---

## Part 3 — Detailed behaviour

### 3.1 Channel table and state

| # | Name | Base | Saved ptrs | Init reg | Interrupt bit |
|---|---|---|---|---|---|
| 0 | SCSI | $010 | yes | yes | $04000000 |
| 1 | sound out | $040 | yes | yes | $00800000 |
| 2 | optical | $050 | no | yes | $02000000 |
| 3 | sound in | $080 | yes | yes | $00400000 |
| 4 | printer | $090 | no | yes | $01000000 |
| 5 | SCC | $0C0 | no | no | $00200000 |
| 6 | DSP | $0D0 | no | yes | $00100000 |
| 7 | Ethernet transmit | $110 | yes | yes | $10000000 |
| 8 | Ethernet receive | $150 | yes | yes | $08000000 |
| 9 | video | $180 | no | no | $00000020 |
| 10 | R2M | $1C0 | no | yes | $00040000 |
| 11 | M2R | $1D0 | no | yes | $00080000 |

Per channel: CSR (32-bit), saved[4], current[4]. Controller: soundOutSent, sccToMemory,
optical FIFO (16 bytes, size, limit), turbo, Ethernet flags, and the SCSI state (3.10).

CSR state bits: ENABLE $01000000, SUPDATE $02000000, (READ $04000000), COMPLETE $08000000,
BUSEXC $10000000. CSR command bits on write: SETENABLE $00010000, SETSUPDATE $00020000,
SETREAD $00040000, CLRCOMPLETE $00080000, RESET $00100000, INITBUF $00200000 (non-turbo) /
$00800000 (turbo).

### 3.2 register(at:)

Address must be in [$02000000, $02020000) and long-aligned, else nil. offset := (address −
$02000000) AND $1EFFF (bit 12 ignored). For each channel in table order, first match wins:
- offset = base → CSR.
- offset in [$4000 + base, +16) → current((offset − ($4000 + base)) / 4).
- channel has saved pointers and offset in [$4000 + base − 16, $4000 + base) → saved(index).
- channel has an init register and offset = $4200 + base → initial.
Else nil.

Performance: every register lies below offset $4400, so the decode may be one load from a
table of one byte per long offset below $4400 (channel × 16 + kind), built once by running
the search above in table order. The answers must equal the search's for every address.

### 3.3 readLong / writeLong

Read: CSR; saved[i]; current[i]; initial → current[0] (reads back next).
Write: saved[i] / current[i] := value. initial → current[0] := value; on channel 0 also
reset the SCSI FIFO with starting offset value AND 15 (3.10). CSR → 3.5 (may throw).

### 3.4 reset()

Every CSR := 0 (pointers kept). soundOutSent false; SCSI FIFO reset (offset 0); SCSI
direction false; SCC direction false.

### 3.5 CSR write (value)

1. initbuf := value has the INITBUF bit for the board type.
2. Channel 0: SCSI direction toMemory := SETREAD bit; if initbuf, reset the SCSI FIFO.
   Channel 5: SCC toMemory := SETREAD bit.
3. RESET bit: CSR &= NOT (COMPLETE | SUPDATE | ENABLE).
4. initbuf on the optical channel: optical FIFO size and limit := 0.
5. SETSUPDATE: CSR |= SUPDATE.
6. memToMem := not turbo and channel is R2M or M2R.
7. SETENABLE: CSR |= ENABLE; if memToMem and current next = current limit, clear ENABLE again.
8. CLRCOMPLETE and (turbo or ENABLE now set): clear COMPLETE. (Non-turbo ignores
   CLRCOMPLETE on a disabled channel.) **[compat]**
9. Store CSR. Ethernet channel → ethernetStarted := true.
10. If COMPLETE is clear: clear the channel's interrupt bit.
11. If SETENABLE and memToMem and both R2M and M2R are enabled: throw `memoryToMemory` (after
    storing the CSR).

### 3.6 Limit handling ("limit interrupt")

If current next = current limit: CSR |= COMPLETE; if SUPDATE set: next := start, limit :=
stop, clear SUPDATE (chain); else clear ENABLE. Then, whenever COMPLETE is set (even from
earlier), set the channel's interrupt bit.

### 3.7 Ethernet

**finish(channel, fault)**: CSR |= COMPLETE. Fault: CSR |= BUSEXC, ENABLE cleared. Else if no
SUPDATE: ENABLE cleared. Else: next := start, limit := stop, SUPDATE cleared, and on turbo
saved next := new next **[compat]**. Set the channel's interrupt bit.

**ethernetTransmit(buffer, ram)**: channel 7 not enabled → nil. address := next; limit :=
current limit AND $3FFFFFFF (strip EOP $80000000 and BOP $40000000). If buffer is empty: saved
next := address. requested := limit − address (0 if limit < address). available := RAM bytes
from the address's index to the end (0 if invalid). count := min(requested, available, max(0,
65536 − buffer length)) **[compat]** 64 KiB cap. Append those RAM bytes. next := address +
count. fault := limit < address or count ≠ requested. finish. Return (not fault) and the
original limit had EOP.

**ethernetReceive(packet, position, endOfChain, ram)**: channel 8 not enabled → return.
address := next, limit := current limit; either not 16-byte aligned → throw
`unalignedEthernetReceive`. If position = 0: saved next := address. requested := min(limit −
address, packet length − position) (0 if limit < address). count := min(requested, RAM bytes
available at the address). Copy packet[position…] into RAM; position += count; endpoint :=
address + count; next := endpoint. fault := limit < address or count ≠ requested. If no fault
and the packet is complete: saved limit := endpoint; on turbo: ethernetSavedNibble := endpoint
AND 15, and if SUPDATE was clear in the CSR at entry: next := min(limit, (endpoint AND NOT 15)
+ 16) (includes an extra burst on an aligned endpoint — **[compat]**); if endOfChain: next |=
BOP. Then finish.

### 3.8 Optical (channel 2, 16-byte burst FIFO)

Prologue: not enabled → do nothing (no limit handling). Limit not a multiple of 16 or next not
a multiple of 4 → throw `unalignedOptical`.

**opticalRead (memory → ECC buffer)**: loop while next < limit:
1. If FIFO limit < 16: while next < limit and FIFO limit < 16: read the big-endian long at
   next (index + 4 must fit in RAM, else bus-fault and leave the loop); append its 4 bytes;
   next += 4; FIFO limit += 4, FIFO size += 4.
2. FIFO limit < 16 → stop (partial burst stays).
3. Move bytes from the FIFO (oldest first: index limit − size) to buffer.data[buffer.size]
   while FIFO size > 0 and buffer.size < buffer.limit.
4. FIFO still has bytes → stop. Else FIFO limit := 0.
Then limit handling (3.6).

**opticalWrite (ECC buffer → memory)**: loop while next ≤ limit:
1. If FIFO limit < 16: while FIFO limit < 16 and buffer.size > 0: FIFO[limit] :=
   buffer.data[buffer.limit − buffer.size]; buffer.size −= 1; FIFO limit, size += 1.
2. FIFO limit < 16 → stop.
3. While next < limit and FIFO size > 0: write 4 bytes FIFO[16 − size …] at next (bus-fault if
   index + 4 doesn't fit; leave loop); next += 4; size −= 4.
4. FIFO still has bytes → stop. Else FIFO limit := 0.
Then limit handling.

### 3.9 soundOut(ram) → Range

1. If soundOutSent: clear it; if channel 1 enabled, limit handling (interrupt for the buffer
   handed over last time).
2. Not enabled → empty range.
3. next &= NOT 3; limit &= NOT 3. next ≥ limit → empty range.
4. count := min(limit − next, 2048). If next or next + count − 1 is not in RAM: bus-fault,
   empty range.
5. next += count; soundOutSent := true; return RAM index range [index(next), +count).

### 3.10 SCSI channel (SCSIDMA)

State: FIFO bytes, offset (0–15, bytes of the first burst skipped), burstReady,
toMemory direction. The FIFO is fixed storage read from a head index: taking bytes from the
front must not shift the rest or reallocate (performance only; the bytes are the same).

- reset FIFO(offset = 0): empty, offset set, burstReady false.
- enabled-for-receive: ENABLE and toMemory, else false; then next must be long-aligned and
  limit 16-byte aligned, else throw `unalignedSCSI`.
- store word: if next ≥ limit → false. If RAM index + 4 doesn't fit: bus-fault, limit
  handling, false. Else write the first 4 FIFO bytes at next, remove them, next += 4, true.

**scsiReceive(nextByte)** — at most one burst per call: not enabled-for-receive → false. If
not burstReady: pull bytes while offset + FIFO count < 16 and nextByte gives one; if offset +
count = 16: burstReady, filled := true. If burstReady: store words while ≥ 4 bytes and stores
succeed; FIFO empty → offset 0, burstReady false. Limit handling. Return filled.

**scsiSend(accept)**: ENABLE clear → false (direction bit ignored). Alignment check as above.
If not burstReady: while next < limit and offset + count < 16: read 4 RAM bytes at next (bus-
fault and stop if out of RAM), append, next += 4; offset + count = 16 → burstReady, filled.
If burstReady: offer bytes from the front while accept returns true; FIFO empty → offset 0,
burstReady false. Limit handling. Return filled.

**scsiIdle**: true if ENABLE clear; else FIFO empty and not burstReady and COMPLETE clear and
next ≠ limit and alignment valid.

**scsiFlush** — non-turbo: requires enabled-for-receive (may throw) and next < limit; pad the
FIFO with zeros to 4 bytes; store one word (even an all-zero word from an empty FIFO); FIFO
empty → offset 0, burstReady false; limit handling. Turbo: requires ENABLE and toMemory (no
alignment check); up to 16 times while next < limit: write one byte (FIFO front, or 0 when
empty) at next (bus-fault and stop if not RAM), next += 1; FIFO empty → offset 0, burstReady
false; limit handling. **[compat]**

### 3.11 Floppy over the SCSI channel

**floppyToMemory(nextByte)**: ENABLE clear → return. Alignment check (throw `unalignedSCSI`).
While ENABLE: if not burstReady: pull bytes until 16 or none; fewer than 16 → stop;
burstReady. Store words while ≥ 4 and successful. FIFO not empty → stop (a burst with no room
stays). burstReady false. After the loop: limit handling.

**floppyFromMemory(accept)**: return if ENABLE clear and no burst ready. Alignment check.
While (ENABLE and next < limit) or burstReady: if not burstReady: read longs into the FIFO
while next < limit and < 16 (bus-fault stops); fewer than 16 → stop; burstReady. Offer bytes
while accepted. FIFO not empty → stop. burstReady false. Then limit handling. A burst already
read is delivered even after the channel finished.

### 3.12 DSP, SCC, video

- dspReady: channel 6 enabled and next < limit.
- dspByte(byte, toMemory): not ready → (0, false). next not in RAM → bus-fault, (0, false).
  toMemory: RAM[next] := byte, value 0; else value := RAM[next]. next += 1; end := next =
  limit; if end, limit handling. Return (value, end).
- sccTransmitReady: channel 5 enabled, direction not toMemory, next < limit.
- sccTransmitByte: not ready → nil. next not in RAM → bus-fault, nil. next += 1; limit
  handling; return the byte at the old next.
- videoRetrace: only if channel 9's current limit = $EA: CSR |= COMPLETE and set its interrupt
  bit. **[compat]** (cleared by the guest through CLRCOMPLETE.)

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `dmaDecodesCSRAndPointerRegisters` | SCSI CSR $02000010, next $02004010, saved next $02004000, init $02004210, bit-12 alias $02005010; unaligned and out-of-range addresses nil. |
| `dmaPointersReadBackAndInitBufferReadsNext` | Pointer read-back; init register reads next. |
| `dmaCSRCommandsSetAndResetState` | $00030000 → CSR $03000000; RESET → 0. |
| `dmaMemoryToMemoryThrowsOnNonTurbo` | Enabling both R2M and M2R with next ≠ limit throws `memoryToMemory`. |
| `dmaEthernetTransmitReadsMainMemoryAndFaultsOutsideIt` | A 4-byte EOP descriptor returns true with RAM bytes 8–11; a descriptor outside RAM returns false and sets BUSEXC. |

| `dmaTrafficChecksumIsStable` | 4 KiB through the SCSI channel each way (ESP receive, then send) and through the DSP channel a byte at a time each way give a fixed checksum of the bytes, RAM and interrupts. |
| `dmaRegisterDecodeMatchesTheChannelTableEverywhere` | register(at:) equals a plain search of the channel table for every byte address from $01FFFFF0 to $0202000F. |
| `dmaBenchmark` | Opt-in (`MACXT_DMA_BENCHMARK=1`): the traffic above over 4 MiB, and 163,840 register decodes. Reference (release): traffic 81 → 51 ms, decode 2.83 → 0.54 ms, same checksums. |

Board-level SCSI, floppy, optical, sound and DSP DMA tests live in MacXT.

## Part 5 — Not modelled
Memory-to-memory transfers (throw), sound in, printer, SCC receive, any DMA target other than
main memory, bus timing and arbitration, non-32-bit CSR writes (consumer's responsibility).
