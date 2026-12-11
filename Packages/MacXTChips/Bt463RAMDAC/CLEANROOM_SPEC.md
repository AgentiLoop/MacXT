# Bt463RAMDAC — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/Bt463RAMDAC/` (library product `Bt463RAMDAC`), the
MPU (host-processor) register interface of a Brooktree Bt463 RAMDAC.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: every statement below was derived by reading the current sources
(`Sources/Bt463RAMDAC/Bt463.swift`, MacXT HEAD 5defc07) and the package's test file. Where
the implementation makes a choice the Brooktree databook does not force, or simplifies the
real chip, it is marked **[compat]** — the new implementation must reproduce it to be a
drop-in replacement for the consumers (MacXT's color boards and the NeXTdimension package).

Reference document for the implementing team: Brooktree *Product Databook* 1991, Bt463,
"MPU interface", pp. 4-281–4-282, Table 2.

Notation: bit 0 is least significant. "Port n" means the two-bit register select C1:C0 = n.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `Bt463RAMDAC` and test target `Bt463RAMDACTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | States the file is a legacy extraction from MacXT, not a clean-room implementation. |
| `EXTRACTION.json`, `PROVENANCE.json` | 15 each | Identical. SHA-256 of the original MacXT file and of the extracted package files. |
| `Sources/Bt463RAMDAC/Bt463.swift` | 89 | The whole device: the `Bt463` value type, its address/sequencing state, register storage, palette storage and the two byte-access methods. |
| `Tests/Bt463RAMDACTests/Bt463Tests.swift` | 49 | Swift Testing; see Part 4. |

Architecture note: one value type holds all state. Copying it copies the whole chip.
Video output is NOT produced by this package; the consumers render directly from their
video memory. The RAMDAC only stores what the host writes and returns what it reads.

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct Bt463` | One chip. |
| `public init()` | All storage zero, address 0, sequence position 0. **[compat]** Zero initialisation is policy; the real chip's power-on contents are undefined. |
| `public mutating func readByte(_ register: UInt32) -> UInt8` | Host read of port `register & 3` (higher bits ignored). Part 3.3. |
| `public mutating func writeByte(_ value: UInt8, register: UInt32)` | Host write of port `register & 3`. Part 3.3. |

Nothing else is public. The type has no `Equatable`/`Sendable` conformance requirement.

Consumers:
- MacXT color boards map the four ports at physical $02018100–$02018103 (port = low two
  address bits).
- NeXTdimension maps them at $FF200000 with one port every four bytes
  (port = `(address >> 2) & 3`); word and long accesses use the top byte of the bus value.

---

## Part 3 — Detailed behaviour (Bt463.swift)

### 3.1 State

| Item | Width / size | Meaning |
|---|---|---|
| address | 12 bits (0…$FFF) | The internal address register. |
| component | small integer | Position within the current multi-byte transfer (0, 1, 2). |
| window latch | 32 bits | Assembles / holds a 24-bit window-type entry. |
| register words | $310 entries × 32 bits | Indexed directly by address $000…$30F. Only the addresses in 3.2 are ever touched. |
| palette | 528 entries × 3 bytes | Colour-map entries for addresses $000…$20F (528 = $210). |

### 3.2 Register-port widths (port 2)

The width of the register at the current address decides how many byte cycles make one
access:

| Address range | Width |
|---|---|
| $100–$101 (cursor colours) | 3 |
| $20E–$20F | 3 |
| $300–$30F (window-type table) | 3 |
| $200–$203, $205–$20D, $220 | 1 |
| everything else (including $204) | 0 = no register |

### 3.3 Port dispatch

**Read:**
- Port 0: set component := 0; return address bits 7..0.
- Port 1: set component := 0; return address bits 15..8 (in practice bits 11..8, since the
  address never exceeds $FFF; high nibble therefore reads 0).
- Port 2: register-port transfer with no data (3.5).
- Port 3: palette-port transfer with no data (3.4).

**Write:**
- Port 0: address := (address AND $F00) OR value; component := 0.
- Port 1: address := (address AND $0FF) OR ((value AND $0F) << 8); component := 0. The
  upper four bits of the written byte are discarded.
- Port 2: register-port transfer with data `value` (3.5). Result discarded.
- Port 3: palette-port transfer with data `value` (3.4). Result discarded.

Note: reading port 0 or 1 restarts the R-G-B sequence (component := 0) without changing
the address. This is relied on by a test.

### 3.4 Palette port (port 3)

Every palette access, valid or not, advances the sequence with width 3 (3.6).

- If address ≥ 528: a write is ignored and a read returns 0. The sequence still advances.
  **[compat]**
- Otherwise the byte at palette offset `address × 3 + component` is written (write) and
  that byte is returned (read returns the stored byte; for a write the stored value equals
  the written value).

Component 0, 1, 2 correspond to red, green, blue.

### 3.5 Register port (port 2)

1. Look up the width for the current address (3.2). If width is 0: return 0, store
   nothing, and do NOT advance the sequence (address and component unchanged).
   **[compat]**
2. Otherwise the sequence advances with that width after the access, whatever happens
   below (3.6).
3. Address $200: always returns $2A (an ID value); writes are discarded. **[compat]**
4. Address $220: always returns $0A (a revision value); writes are discarded. **[compat]**
5. Addresses $300–$30F (window-type table, 24-bit entries, byte lane = component × 8):
   - Write: if component = 0, clear the window latch first. Replace the latch's byte lane
     with the value. If component = 2, copy the whole latch into the register word for
     this address. So an entry is committed only by the third byte; an interrupted write
     (fewer than three bytes before the address is reloaded) leaves the stored entry
     unchanged.
   - Read: if component = 0, load the latch from the stored register word. Return the
     latch's byte lane.
   - The same latch is used by reads and writes; a sequence mixing them operates on
     whatever the latch holds. **[compat]**
6. Every other register with width 1: the byte lane is always lane 0. Write replaces bits
   7..0 of the stored word; read returns bits 7..0.
7. Every other register with width 3 ($100–$101, $20E–$20F): byte lane = component × 8.
   Write replaces that lane of the stored word; read returns that lane.

### 3.6 Sequencing ("finish")

After an access with width W: component := component + 1. If component ≥ W, then
component := 0 and address := (address + 1) AND $FFF (wraps from $FFF to $000).

Consequences:
- Width-1 registers auto-increment the address after every byte.
- Width-3 registers and the palette increment after every third byte.
- Six consecutive palette writes starting at address $20F write entry $20F (bytes 1, 2, 3),
  then hit address $210 (≥ 528, ignored), leaving the address at $211.
- Three palette writes at $FFF wrap the address to $000.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `bt463AddressCyclesAndPaletteBoundary` | Palette entry $20F stores/reads back three bytes; the entry past it is ignored and reads 0; address increments to $211 after six bytes; wrap from $FFF to 0; reading port 1 restarts the RGB sequence; only 12 address bits exist ($F2 written to port 1 reads back as 2). |
| `bt463CursorAndWindowTransactions` | Cursor colour registers $100–$101 take three bytes each and read back; the address increments after each three-byte group; a window entry at $30F commits on the third byte, increments the address to $310, and an interrupted two-byte write does not replace the entry. |

Acceptance for a clean-room implementation: write independent tests from this specification
covering at least the behaviours above, plus the $200/$220 fixed values and the "no
register" case (returns 0, no address advance).

## Part 5 — Not modelled
Pixel output, overlay and cursor rendering, the hardware cursor pattern RAM, the window
type's effect on display, any timing. Register addresses not listed in 3.2 do not exist.
