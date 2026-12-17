# MB8795Ethernet — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/MB8795Ethernet/` (library product `MB8795Ethernet`),
the Fujitsu MB8795 Ethernet controller of NeXT boards (non-turbo and turbo variants), its
link selection, frame filtering, and the DMA/host-network hand-off.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/MB8795Ethernet/Ethernet.swift` (MacXT HEAD
b59304c) and the package's test file. Register addresses/bit names come from NetBSD
`sys/arch/next68k/dev/mb8795reg.h` rev 1.5. Turbo register behaviour, the DMA trailer, the
synthetic padding and the accelerated scheduling are retained compatibility policy and are
marked **[compat]**.

Notation: bit 0 is least significant. "TXSTAT" etc. are the chip byte registers (3.1).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `MB8795Ethernet` and test target `MB8795EthernetTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy extraction from MacXT baseline 2543253; not clean-room. |
| `EXTRACTION.json`, `PROVENANCE.json` | 202 lines | Source/extracted hashes (shared extraction record). |
| `Sources/MB8795Ethernet/Ethernet.swift` | 247 | Two protocols (`EthernetDMA`, `NetworkAttachment`) and the `Ethernet` value type: registers, reset, link decision, address filter, receive/transmit through DMA, polling/scheduling, interrupt lines. |
| `Tests/MB8795EthernetTests/EthernetTests.swift` | 15 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public protocol EthernetDMA`
Supplied by the machine's DMA controller (NeXTDMA's `DMAController` conforms).

| Requirement | Meaning |
|---|---|
| `var ethernetReceiveArmed: Bool { get }` | Receive channel has a buffer ready. |
| `var transmitBusException: Bool { get }` | Transmit channel's CSR has bus exception set. |
| `mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, endOfChain: Bool, ram: inout [UInt8], interrupts: inout UInt32) throws` | Copy from `bytes[position...]` into memory, advancing `position` by what was stored. `endOfChain` true when this frame has already been partially stored (continuation). |
| `mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?` | Append one descriptor's bytes. nil = channel not enabled; true = descriptor marked end of packet; false = more to come (or fault). |

### 2.2 `public protocol NetworkAttachment: AnyObject, Sendable`
`func transmit(_ frame: [UInt8])` and `func receive() -> [UInt8]?`. Frames exclude the FCS.

### 2.3 `public struct Ethernet`

| Member | Behaviour |
|---|---|
| `init()` | State of 3.1. |
| `struct BusError: Error` | Public `address: UInt32`, `write: Bool`. |
| `enum Link` | `disconnected`, `loopback`, `thinWire`, `twistedPair`. |
| `var network: (any NetworkAttachment)?` | Host attachment; nil = no cable. |
| `var turbo: Bool` | Turbo register variant. Default false. |
| `var megabitsPerSecond: Int` | Default 10. |
| `static let speeds = [10, 100, 1000, 2500]` | Choices offered by the consumer UI. |
| `static let receiveInterrupt: UInt32 = 0x0000_0200` | Board interrupt bit. |
| `static let transmitInterrupt: UInt32 = 0x0000_0400` | Board interrupt bit. |
| `var pace: Int` | max(1, 5000 / megabitsPerSecond). |
| `var modeWritten: Bool` | Set true by any write of TXMODE or RXMODE; never cleared by the package. Default false. |
| `static func register(_ address: UInt32, turbo: Bool = false) -> UInt32?` | 3.2. |
| `mutating func reset(interrupts: inout UInt32)` | 3.3. |
| `func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8` | 3.4. |
| `mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32)` | 3.5. |
| `func link(twistedPair: Bool, thinWireOnly: Bool) -> Link` | 3.6. |
| `mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws -> Int?` | 3.10. Returns the delay in microseconds before the next call, or nil while in reset. |

---

## Part 3 — Detailed behaviour (Ethernet.swift)

### 3.1 State and initial values

| Item | Initial |
|---|---|
| TXSTAT (offset 0) | $80 (transmitter ready) |
| TXMASK (1), RXSTAT (2), RXMASK (3), TXMODE (4), RXMODE (5) | 0 |
| reset latch (6, non-turbo read-back) | 0 |
| auxiliary latch (14, non-turbo) | 0 |
| node ID (8–13) | six zero bytes |
| in reset | true |
| outgoing buffer | empty |
| incoming reception | none (a reception = bytes, position, chained flag) |
| held-since time | none |
| poll interval | 500 |

### 3.2 Address decode

If address ∉ [$02006000, $02007000): nil. offset = address AND (15 if turbo else 31). Return
offset if < 16, else nil. So non-turbo registers repeat every 32 bytes with offsets 16–31
unmapped; turbo registers repeat every 16 bytes.

### 3.3 reset(interrupts)

in reset := true; clear outgoing; drop incoming; held-since := none; interval := 500;
TXSTAT := 0 if turbo else $80; RXSTAT := 0; recompute interrupts (3.11). Masks, modes, node
ID and latches are kept.

### 3.4 readByte(at, savedNibble)

Undecodable address: throw BusError(address, write: false). By offset:
- 0 TXSTAT; 1 TXMASK; 3 RXMASK; 4 TXMODE; 5 RXMODE.
- 2 RXSTAT, except turbo with (TXMODE AND 6) = 0: throw BusError. **[compat]**
- 6: non-turbo → reset latch. Turbo → ($80 if in reset) OR ($40 if TXMODE bit 2 set and
  `network` is nil).
- 7: turbo → savedNibble AND 15 (the DMA's saved receive nibble supplied by the consumer);
  non-turbo → 0.
- 8–13: node ID byte (offset − 8).
- 14: turbo → 0; non-turbo → auxiliary latch.
- 15: 0.

### 3.5 writeByte(value, at, interrupts)

Undecodable address: ignored (no error, interrupts untouched). By offset:
- 0: TXSTAT &= NOT (value AND ($BE turbo / $0F non-turbo)) — write 1 to clear.
- 1: TXMASK := value AND ($BE / $AF).
- 2: RXSTAT &= NOT (value AND ($DF / $8F)).
- 3: RXMASK := value AND ($DF / $9F).
- 4: TXMODE := value; modeWritten := true.
- 5: RXMODE := value; modeWritten := true.
- 6: reset latch := value; if bit 7 set → reset (3.3); else in reset := false.
- 8–13: node ID byte.
- 14: auxiliary latch := value.
- 7, 15: no effect.
Then recompute interrupts (3.11).

### 3.6 link(twistedPair, thinWireOnly)

The consumer passes its board configuration.
- Turbo: TXMODE bit 1 set → loopback; else TXMODE bit 2 set and network present →
  twistedPair; else disconnected.
- Non-turbo:
  1. twistedPair and not thinWireOnly → twistedPair if network present, else disconnected.
  2. Else TXMODE bit 1 clear → loopback. (Note: non-turbo loopback is selected by the bit being
     CLEAR.) **[compat]**
  3. Else thinWireOnly and network present → thinWire; else disconnected.

### 3.7 Address filter (accepts frame)

Frames shorter than 6 bytes are rejected. destination = first 6 bytes; broadcast = all $FF.
- Turbo: accept iff RXMODE bit 7 set AND (RXMODE bit 0 set (promiscuous) OR broadcast OR
  (RXMODE bit 1 set AND destination = node ID)).
- Non-turbo: n = 5 if RXMODE bit 4 set, else 6; own = first n bytes equal node ID's first n.
  multicast = frame byte 0 bit 0. By RXMODE bits 1..0:
  - 0: reject all.
  - 1: broadcast OR own OR (multicast AND (byte0 AND $FE) = nodeID[0] AND bytes 1–2 = node
    ID bytes 1–2).
  - 2: broadcast OR own OR multicast.
  - 3: accept all.

### 3.8 Enqueue (frame arrives at the chip)

Only when no reception is pending and the filter accepts. The stored bytes are the frame
followed by max(4, 64 − frame length) zero bytes (synthetic FCS / minimum-length padding).
**[compat]** Position 0, not chained. Set TXSTAT bit 6 ($40, receive in progress / transmit
blocked). Otherwise the frame is silently dropped.

### 3.9 Receive DMA step

If no reception: nothing (returns false). Otherwise remember the position, call
`dma.ethernetReceive(bytes, position, endOfChain: chained, ...)` (errors propagate), then:
- Position unchanged (no buffer): RXSTAT bit 0 ($01, overflow) set; turbo also clears RXMODE
  bit 7 (receiver disabled). **[compat]** Then finish.
- Position advanced but not at the end: chained := true, keep the reception, return true.
- Reached the end: RXSTAT bit 7 ($80, packet OK); if the link is loopback, TXSTAT bit 5
  ($20). Then finish.
Finish: drop the reception, clear TXSTAT $40, return whether position advanced.

### 3.10 Transmit DMA step

1. Proceed only if TXSTAT $40 is clear and (turbo: TXMODE bit 7 set; non-turbo: TXSTAT bit 7
   set). Else return false.
2. end := dma.ethernetTransmit(into: outgoing, ...).
3. end = nil (channel off): if outgoing non-empty, set TXSTAT bit 3 ($08) and clear
   outgoing. Return false.
4. If dma.transmitBusException: TXSTAT $08, clear outgoing, return false.
5. If no bytes were appended: return false.
6. Non-turbo: clear TXSTAT bits 5–4 ($30).
7. Link disconnected: TXSTAT bit 1 ($02), clear outgoing.
8. Otherwise:
   - Non-turbo: the appended chunk carries a 15-byte DMA trailer. If the chunk is ≤ 15
     bytes: clear outgoing and return true. Else remove the last 15 bytes. **[compat]**
   - If turbo or end: frame := outgoing; clear outgoing; if link is thinWire or twistedPair
     → network.transmit(frame); if link is thinWire or loopback → enqueue(frame) (3.8).
9. Turbo: set TXSTAT $80. Return true.

### 3.11 Interrupt lines

Clear both board bits; set `transmitInterrupt` if TXSTAT AND TXMASK ≠ 0; set
`receiveInterrupt` if RXSTAT AND RXMASK ≠ 0.

### 3.12 io(link, now, dma, ram, interrupts) — polling and scheduling **[compat]**

1. If in reset: return nil (nothing else happens).
2. moved := false.
3. If no reception is pending and the link is thinWire or twistedPair:
   - If megabitsPerSecond > 10 and the DMA receive is not armed and
     now − (held-since, or now if none) < 500 (wrapping subtraction): held-since := held-since
     or now (hold off polling the host for up to 500 µs).
   - Else: held-since := none; up to 256 times: stop if a reception is pending or
     network.receive() returns nil; else enqueue the frame and moved := true.
4. Receive DMA step (3.9) with loopback = (link = loopback); true → moved.
5. Transmit DMA step (3.10); true → moved.
6. Recompute interrupts.
7. Return value:
   - 10 Mbit/s: 500 if no reception pending, else 40.
   - Otherwise, reception pending: max(1, 400 / megabitsPerSecond).
   - Otherwise interval := pace if moved, else min(500, interval × 2); if held-since is set
     return max(interval, 500 − (now − held-since)); else return interval.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `registerAndInterruptContract` | TXSTAT reads $80 after init; unmasking TXSTAT bit 7 raises the transmit interrupt; node ID byte reads back; reading address 0 throws BusError; $02006010 unmapped non-turbo but register 0 on turbo. |

Further coverage lives in MacXT's `Tests/MacXTTests/EthernetTests.swift` (board-level). A
clean-room team should add its own tests for 3.7–3.12.

## Part 5 — Not modelled
Real CRC generation/checking, collisions and retries, media timing, the chip's internal
FIFO, multicast hash filtering beyond 3.7, statistics.
