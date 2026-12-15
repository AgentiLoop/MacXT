# NeXTOpticalController — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTOpticalController/` (library product
`NeXTOpticalController`), the NeXT optical storage processor (OSP) registers at $02012000
with no optical drive connected, and its two-buffer ECC engine.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTOpticalController/Optical.swift` (MacXT
HEAD f8d9567) and the package's test file. No NeXT or Canon manual for the OSP is held; only
what NeXTSTEP's driver and the ROM self-test ask is modelled. With no drive, drive commands
are ignored and only the memory-to-buffer ECC paths used by the ROM self-test complete.
Policy choices are marked **[compat]**.

Notation: bit 0 is least significant. "raise(b)" = status |= b, then update the line (3.3).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTOpticalController` and test target `NeXTOpticalControllerTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `OpticalECC` (package `MacXTChips`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/NeXTOpticalController/Optical.swift` | 275 | `OpticalDMA` protocol and the `OpticalController` value type: registers, interrupt line, ECC state machine using `ReedSolomon.encodeSector/decodeSector`. |
| `Tests/NeXTOpticalControllerTests/OpticalTests.swift` | 78 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public protocol OpticalDMA`
The board's optical DMA channel ($50); NeXTDMA's `DMAController` conforms.
- `mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws` — memory → buffer: store bytes at `data[size]`, incrementing `size`, while `size < limit` and the channel has data.
- `mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws` — buffer → memory: take bytes from `data[limit − size]`, decrementing `size`, while `size > 0` and the channel has room.

### 2.2 `public struct OpticalController`

| Member | Behaviour |
|---|---|
| `enum Unsupported: Error, CustomStringConvertible` | `eccBufferState` → "Unimplemented optical ECC buffer state"; `floppySelect` → "Unimplemented optical control: floppy select". |
| `static let interrupt: UInt32 = 0x0000_2000` | Board interrupt bit. |
| `static let eccStepClocks = 250` | CPU cycles between ECC steps the consumer schedules while `eccPending`. |
| `static let dataSize = 1024`, `static let diskSize = 1296` | Sector data size; encoded sector size (36 × 36). |
| `struct Buffer` | `var data: [UInt8]` (1296 zeros), `var size = 0`, `var limit = 1024`, `init()`. |
| `private(set) var eccPending: Bool` | True while another ECC step must be scheduled. |
| `init()` | 3.1. |
| `static func register(_ address: UInt32) -> Int?` | address ∈ [$02012000, $02014000) and (address AND $1F) ≤ $16 → address AND $1F; else nil (block repeats every $20). |
| `mutating func reset(interrupts:)` | Back to `init()` state; clear the line. |
| `func readByte(_ register: Int) -> UInt8` | 3.2. |
| `mutating func writeByte(_ value: UInt8, register: Int, interrupts:) throws` | 3.2. |
| `mutating func eccStep<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts:) throws` | 3.5. |

---

## Part 3 — Detailed behaviour (Optical.swift)

### 3.1 State (all zero after init/reset — **[compat]** not a documented reset value)

Track high/low (regs 0, 1); sector (2); sector-count byte (3) and sector count (int, 0 after
init); status (4); mask (5); control[17] for regs $06–$16: [0] CSR2, [1] CSR1, [2]/[3] drive
command/status high/low ($08/$09), [4] error status ($0A, read-only), [5] ECC count ($0B,
read-only), [6…16] init, format, mark, $0F, flags 0–6. Two buffers, input index 0, output
index 1. Mode read/write (read). State done | filling | correcting | draining | waiting
(done). repeatBlock false. eccPending false.

Status bits: ECC done $08, data error $80. CSR2 bits: toggle $04, clear $08, blocks $10, mode
$20 (encoded/disk-size data), ECC disabled $40.

### 3.2 Registers

**Read:** 0 track high; 1 track low; 2 sector AND $0F (increment nibble is write-only); 3
sector-count byte; 4 status; 5 mask; $06–$16 control[reg − 6].

**Write** (always followed by updating the line):
- 0, 1: track high/low. 2: sector (whole byte). 5: mask.
- 3: sector-count byte := value; sector count := 256 if value = 0, else value.
- 4: value bit 1 (floppy select) → throw `floppySelect` (nothing changes). Else status &=
  NOT (value AND $FC) (write 1 to clear bits 7–2; bit 0 RESET ignored — no drive).
- 6 (CSR2): control[0] := value; toggle → swap input/output indices; clear → both buffers
  size := 0, limit := 1024; status &= NOT 3 (drive selection connects nothing).
- 7 (CSR1): control[1] := value; value = 0 → formatter reset: state done, eccPending false,
  ECC count 0, error status 0. Bit 7 → start read (3.4). Bit 6 → start write. Bit 5 (Read
  Status) → control[2] := control[3] := 0 (no drive). Applied in that order.
- $0A, $0B: ignored (read-only).
- other ($08, $09, $0C–$16): control[reg − 6] := value.

### 3.3 Interrupt line
Set `interrupt` if status AND mask ≠ 0, else clear it.

### 3.4 Engine helpers

- start write: only if state is done. mode write; state filling; if CSR2 blocks → repeatBlock
  := true; input buffer size 0, limit 1024; eccPending true.
- start read: only if done. mode read; state correcting; blocks → repeatBlock; eccPending.
- sequence done: if repeatBlock: repeatBlock := false; write mode → input size 0, state
  filling; read mode → state correcting; eccPending true; return. Else state done; if CSR2
  disabled → raise(ECC done).
- decode: if CSR2 disabled and mode bit clear: if blocks and repeatBlock, swap buffers. Else if
  input size = 1296: input size := limit := 1024; corrected := ReedSolomon.decodeSector(input
  data); success → if ECC count is 0, ECC count := min(corrected, 255); failure → error status
  := $01, raise(data error); then swap buffers. Else throw `eccBufferState`.
- encode: if CSR2 disabled and mode bit set: if blocks and NOT repeatBlock, swap buffers. Else
  if input limit = 1024: input size := limit := 1296; ReedSolomon.encodeSector(input data);
  swap. Else throw `eccBufferState`.

### 3.5 eccStep

If not eccPending: return. eccPending := false. By state:

- **done**: return.
- **filling**: if input size < limit: limit := 1296 if CSR2 mode bit else 1024; call
  dma.opticalRead(input); if size did not change: error status := $08 (DMA starved),
  raise(data error). Then if size = limit: state correcting. → eccPending := true.
- **correcting**, write mode:
  - CSR2 disabled: decode, sequence done, return.
  - else: encode; state waiting; if sector count = 1, raise(ECC done). → eccPending true.
- **correcting**, read mode:
  - CSR2 disabled: if blocks: input size := limit := 1024. encode.
  - else: if input size ≠ 1296, stay (eccPending true — a disk sector never arrives without a
    drive). Else decode; if sector count = 0, raise(ECC done). **[compat]** (sector count is
    never decremented; 0 only before register 3 is written.)
  - state draining. → eccPending true.
- **draining**: before := output size; dma.opticalWrite(output). Unchanged → sequence done,
  return. Now 0 → call opticalWrite once more, sequence done, return. Else eccPending true.
- **waiting**: if output size = 0: sequence done; if sector count > 0, start write; return.
  Else eccPending true (waits for a disk write that never comes).

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `opticalDecodesRegistersEveryThirtyTwoBytes` | $00, $16 decode; $17 not; repeat at $20; nil at $02014000. |
| `opticalRegistersReadBackAndFloppySelectIsUnsupported` | Track and sector read-back (increment nibble hidden), error status read-only, floppy select throws, reset clears. |
| `opticalMemoryToBufferPassRaisesECCDone` | With ECC disabled, a start-write pass fills from DMA once and raises ECC done with the interrupt masked in. |
| `opticalEncodeWaitsForADriveThatNeverComes` | With ECC on, a write fills, encodes and waits indefinitely with no memory write and no interrupt. |

MacXT's `OpticalStartupTests` cover the board integration.

## Part 5 — Not modelled
Any optical drive (seek, read, write, eject, status), the formatter's disk modes, floppy
select on 68030 boards (throws), track/sector auto-increment.
