# NeXTADB — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTADB/` (library product `NeXTADB`), the Apple
Desktop Bus controller register block of NeXT turbo boards, modelled with no ADB device
attached.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTADB/ADB.swift` (MacXT HEAD 5defc07) and the
package's test file. No NeXT or Apple manual for this controller is held by the project; only
the timeout path NeXTSTEP exercises is modelled. Policy choices are marked **[compat]**.

Notation: bit 0 is least significant. All registers are 32-bit longs.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTADB` and test target `NeXTADBTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice (not clean-room). |
| `EXTRACTION.json`, `PROVENANCE.json` | 12 each | Identical; source/extracted SHA-256 hashes. |
| `Sources/NeXTADB/ADB.swift` | 93 | The `ADB` value type: address test, long register read/write, control-command handling, interrupt-line computation. |
| `Tests/NeXTADBTests/ADBTests.swift` | 42 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct ADB` | One controller. |
| `public static let interrupt: UInt32 = 0x0000_2000` | The controller's bit in the board interrupt-status word (shared on turbo boards with the video interrupt). |
| `public init()` | All registers 0 (both data longs 0). |
| `public static func contains(_ address: UInt32) -> Bool` | True when `address AND $FFFFFF00 == $02208000`, i.e. $02208000–$022080FF. |
| `public func longRead(_ register: UInt32) -> UInt32?` | 3.2. `register` is the offset within the page ($00–$FC). nil = no readable register. |
| `public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool` | 3.3. false = no writable register. |

Consumer contract (MacXT, turbo boards only): a nil read or false write becomes a bus error;
byte and word writes to the page are bus errors decided by the consumer, not this package.
The consumer passes `address AND $FC` as `register`.

---

## Part 3 — Detailed behaviour (ADB.swift)

### 3.1 State and constants

Registers: interrupt status, interrupt mask, configuration, status, command, bit count,
data[0], data[1] — all 32 bits, initially 0.

Interrupt-status bits: REJECT $01, ACCESS $04, BUS RESET $08.
Status bits: REQUEST $02, TIMEOUT $04, DATA PENDING $08, RESETTING $10, ACCESSING $20,
POLLING $40.

Note: no operation ever sets RESETTING, ACCESSING or POLLING (status is otherwise only
changed by 3.4). Their tests below are therefore dead in practice but are part of the
behaviour definition. **[compat]**

### 3.2 longRead(register)

| Offset | Returns |
|---|---|
| $00 | interrupt status |
| $08 | interrupt mask |
| $18 | configuration |
| $28 | status |
| $30 | command |
| $38 | bit count |
| $80 | data[0] |
| $88 | data[1] |
| anything else (including write-only $10 and $20) | nil |

Reads have no side effects.

### 3.3 writeLong(value, register, interrupts)

| Offset | Effect |
|---|---|
| $00 | interrupt status := interrupt status AND NOT value (write 1 to clear). |
| $08 | interrupt mask := value. |
| $10 | interrupt status := interrupt status OR value (software set). |
| $18 | configuration := value. |
| $20 | control command (3.4); note whether it raised. |
| $30 | command := value. |
| $38 | bit count := value AND $7F. |
| $80 | data[0] := value. |
| $88 | data[1] := value. |
| other | return false, nothing changes, `interrupts` untouched. |

After a successful write, if the offset is ≤ $10 (i.e. $00, $08, $10) or the control
command raised an interrupt: set `interrupt` in `interrupts` when (interrupt status AND
interrupt mask) ≠ 0, otherwise clear it. Other bits of `interrupts` are unchanged. Otherwise
`interrupts` is untouched. Return true.

### 3.4 Control command (offset $20), bits examined in this order

raise(bits): interrupt status := interrupt status OR bits, except that when status has
POLLING, the ACCESS bit is removed from `bits` first.

1. Bit 3 ($08), bus reset: clear POLLING in status; raise(BUS RESET); raised.
2. Bit 2 ($04), transmit command:
   - If status has any of RESETTING, POLLING, ACCESSING: raise(REJECT).
   - Else (no device answers): status := (status AND NOT (DATA PENDING OR REQUEST)) OR
     TIMEOUT; raise(ACCESS).
   - raised either way.
3. Bit 1 ($02): clear POLLING in status.
4. Bit 0 ($01), enable polling: if status has RESETTING or ACCESSING and lacks POLLING:
   raise(REJECT); raised. Enabling polling never sets POLLING. **[compat]** (described in the
   original as "broken in real hardware").

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `adbDecodesOneLongRegisterPage` | Page bounds $02208000–$022080FC; unknown offset $04 unreadable/unwritable; control $20 is write-only; bit count masks to $7F; data[1] reads back. |
| `adbTransmitTimesOutAndRaisesMaskedInterrupt` | Transmit sets status TIMEOUT and interrupt status ACCESS, no line while masked; unmasking raises the line; acknowledging via $00 clears status and line. |
| `adbBusResetAndSoftwareInterrupt` | Bus reset raises BUS RESET and the line when masked in; writing $10 sets status bits and the line. |

## Part 5 — Not modelled
Any ADB device (keyboard, mouse), autopolling, real bus timing, configuration/command/data
register effects beyond storage.
