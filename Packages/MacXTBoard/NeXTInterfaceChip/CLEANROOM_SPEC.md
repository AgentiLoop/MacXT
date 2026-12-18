# NeXTInterfaceChip — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTInterfaceChip/` (library product
`NeXTInterfaceChip`): the NextBus interface chip of a NeXT CPU board as the guest sees it
with no expansion board in the way: a control register and an ID register in the board's
device space, and the slot registers at the top of slot 0.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the private `InterfaceChip` of `NeXTBus.swift` and
`BusMemory.nextBusRegister` as they stood in MacXTCore (MacXT HEAD 0e5636b), the bus code
that called them, the application's `CLEANROOM_SPEC.md` (3.2.3 steps 8–9, 3.2.4 steps 6–7,
3.2.5; that text is now in MacXTMachine's `CLEANROOM_SPEC.md`, same numbers) and the
application's `NBICTests`.
Manual: none held. No NeXT manual for the NextBus interface chip is held by the project.
What is modelled is what the NeXT ROMs, NeXTSTEP 3.3 and OPENSTEP 4.2 read and write; it is
all marked **[compat]** and must be reproduced.

Notation: `$` = hexadecimal; longs are big-endian, "lane" 0 is the most significant byte.
"Device address" = an address after the machine has folded its mirror of the device space.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTInterfaceChip` and test target `NeXTInterfaceChipTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the code came from. |
| `PROVENANCE.json` | 10 | The files it was taken from and their SHA-256. |
| `Sources/NeXTInterfaceChip/InterfaceChip.swift` | 77 | The `InterfaceChip` value type and the two address decodes. |
| `Tests/NeXTInterfaceChipTests/InterfaceChipTests.swift` | 70 | Swift Testing; see Part 4. |

Architecture note: the chip is three stored values with no time and no interrupt output.
It does not raise bus errors itself: where nothing answers it says so (nil or false) and
the machine raises the error.

---

## Part 2 — Public interface (must match exactly)

`public struct InterfaceChip`

| Member | Behaviour |
|---|---|
| `public private(set) var control: UInt32` | The control register. 0 at `init`. |
| `public private(set) var identity: UInt32` | The ID register. 0 at `init`. |
| `public private(set) var irqMask: UInt8` | The slot interrupt mask. 0 at `init`. |
| `public init()` | All three 0. A machine reset replaces the chip with a new one. |
| `public static func holds(_ device: UInt32) -> Bool` | 3.1. Usable from inlined code in other modules. |
| `public static func slotRegister(at address: UInt32) -> Int??` | 3.2. Usable from inlined code in other modules. |
| `public func boardByte(_ offset: UInt32) -> UInt8?` | 3.3. |
| `public mutating func setBoardByte(_ value: UInt8, _ offset: UInt32) -> Bool` | 3.3. |
| `public func slotByte(_ register: Int) -> UInt8` | 3.4. |
| `public mutating func setSlotByte(_ value: UInt8, _ register: Int) -> Bool` | 3.4. |

---

## Part 3 — Detailed behaviour **[compat]**

### 3.1 Board space
`holds(device)` is true for device addresses $02020000–$0202FFFF (64 KiB). The offset
handed to `boardByte` and `setBoardByte` is the device address minus $02020000.

### 3.2 NextBus space and the slot registers
`slotRegister(at: address)` has three answers:

- **nil** — the address is not NextBus space. NextBus space is $20000000–$7FFFFFFF (the
  board spaces of slots 2–7) and $F0000000–$FFFFFFFF (the slot spaces).
- **a register number r** — the address is $F0FFFFE8–$F0FFFFFF, the last 24 bytes of slot 0
  (the CPU board's own slot); r = address AND $1F, so 8 to 31.
- **"no register"** (an optional holding nil) — any other address in NextBus space: every
  other slot, the board spaces, and slot 0 below $F0FFFFE8. With no board in the slot these
  are bus errors.

### 3.3 Board-space bytes
- Offsets 0–3: the control register, lane = offset. Read and written a byte at a time;
  nothing happens on a write but the store.
- Offsets 4–7: the ID register, lane = offset − 4. Write-only here: `setBoardByte` stores
  and returns true, `boardByte` returns nil (the machine raises a bus error on the read).
- Offsets 8–$FFFF: nothing. `boardByte` returns nil, `setBoardByte` returns false and
  changes nothing.

### 3.4 Slot registers
`slotByte(r)`:

| r | Value |
|---|---|
| 8–11 | 0: the interrupt status always reads clear |
| 12 | the interrupt mask |
| 16, 20, 24, 28 | lane 0, 1, 2, 3 of the ID register: one byte of it in the first byte of each long |
| any other | 0 |

`setSlotByte(value, r)`: r = 12 stores the mask and returns true; r = 13, 14, 15 return
true and store nothing; every other r returns false (bus error) and stores nothing. The ID
register cannot be written through the slot registers, nor the interrupt status at all.

The mask is stored and read back only: it gates nothing in this model, because the chip's
interrupt status is never set.

### 3.5 How the machine uses it (MacXT `NeXTBus`)
After the board's own devices have declined a device address, and unless the address is
absent on this board. (On the colour boards every address outside $02000000–$0201FFFF is
absent, a bus error, so nothing of this chip is reached. On the turbo cube the same holds
except for NextBus space: the board-space registers of 3.3 are bus errors there and the slot
registers of 3.4 answer.)

1. `holds` → `boardByte` / `setBoardByte` with the low 16 bits of the address; nil or false
   → bus error at the address accessed.
2. else `slotRegister` → a register → `slotByte` / `setSlotByte` (false → bus error); "no
   register" → bus error.

Word and long accesses are made of byte accesses, most significant first. The machine's
device reset makes a new chip. A NeXTdimension board in slot 2 answers its own board and slot
space before any of this (NeXTdimension `CLEANROOM_SPEC.md` 3.8); its interface chip is that
board's, not this one.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `chipAnswersIn64KiBOfBoardSpace` | `holds` at both ends of $02020000–$0202FFFF and just outside. |
| `controlReadsBackByLaneAndTheIdentityIsWriteOnlyInBoardSpace` | Control bytes by lane, a single byte rewritten; ID bytes taken but not readable; offsets 8 and up neither read nor written; neither register disturbed by the refusals. |
| `slotRegistersShowTheMaskAndTheIdentityABytePerLong` | ID bytes at 16/20/24/28; zeros elsewhere; mask at 12 read back; 13–15 taken and dropped; writes to status and ID refused; a new chip is all zeros. |
| `slotRegistersAreTheTop24BytesOfSlot0` | The three answers of `slotRegister`: addresses outside NextBus space, registers 8/12/16/31, and NextBus addresses with no register. |

Through the machine's bus the same is pinned by the application's `NBICTests`
(`Tests/MacXTTests/NBICTests.swift`).

## Part 5 — Not modelled
What the control register's bits do (store and read back only), interrupt status, the mask's
effect, bus timeouts, and any slot other than the CPU board's own.
