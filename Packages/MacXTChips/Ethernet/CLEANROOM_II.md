# MB8795Ethernet — Clean Room II specification

| | |
|---|---|
| Module | `MB8795Ethernet` (target in `Packages/MacXTChips/Package.swift`, sources in `Ethernet/Sources/MB8795Ethernet/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the file is organised, and what things are called inside it are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the device is

The Fujitsu MB8795 is the 10 Mbit/s Ethernet controller on the NeXT CPU board. It has
separate transmit and receive sections, each with a status register (bits are set by events
and cleared by writing 1s), an interrupt mask, and a mode register; a six-byte station
address used by the receive address filter; and a reset control. Frame data does not pass
through the CPU: two channels of the board's DMA controller move whole frames between main
memory and the chip. The later "turbo" boards contain a compatible but different Ethernet
block (different bit masks, a link/hold status byte and a saved-nibble register for the
receive DMA's last partial word); the same type models both, selected by `turbo`.

In the emulator the chip has no clock. The host calls `io` from time to time; on each call
the chip polls the host network, runs one receive step and one transmit step against the DMA
(through the `EthernetDMA` protocol), updates its interrupt lines, and says how many
microseconds the host should wait before calling again.

## 3. Public interface (fixed)

```swift
public protocol EthernetDMA {
    var ethernetReceiveArmed: Bool { get }
    var transmitBusException: Bool { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}

public struct Ethernet {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    public enum Link { case disconnected, loopback, twistedPair }   // implicitly Equatable/Hashable

    public static let speeds = [10, 100, 1000, 2500]
    public static let receiveInterrupt: UInt32 = 0x0000_0200
    public static let transmitInterrupt: UInt32 = 0x0000_0400

    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond = 10
    public var modeWritten = false

    public init()
    public var pace: Int { get }
    public static func register(_ address: UInt32, turbo: Bool = false) -> UInt32?
    public mutating func reset(interrupts: inout UInt32)
    public func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8
    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32)
    public func link(twistedPair: Bool) -> Link
    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                              ram: inout [UInt8], interrupts: inout UInt32) throws -> Int?
}
```

`BusError` has no public initializer (only the chip creates it). `interrupts` is the host's
interrupt-status word: the chip only ever sets or clears `receiveInterrupt` and
`transmitInterrupt`; every other bit must come back unchanged.

### 3.1 What the chip expects of `EthernetDMA`

- `ethernetReceive(bytes, position:, endOfChain:, …)`: offered the whole frame being received
  and how far it has got; the DMA copies what it can into `ram` and moves `position` on by
  the number of bytes taken (possibly 0, e.g. channel not enabled). `endOfChain` is false on
  the first offer of a frame and true on every later offer of the same frame. Errors it
  throws pass straight out of `io`.
- `ethernetTransmit(into:…)`: returns nil when the transmit channel is not running; otherwise
  appends the next chunk of frame bytes to the given buffer and returns whether that chunk
  ends the frame.
- `transmitBusException`: true if the last transmit transfer faulted.
- `ethernetReceiveArmed`: true when the receive channel is set up to take a frame.

## 4. Programming model

### 4.1 Where the registers are

The chip answers in $02006000…$02006FFF. On the original board the 16 registers repeat every
32 bytes and offsets 16–31 of each 32 are empty; on turbo they repeat every 16 bytes.
`register(address, turbo:)` returns the register number 0–15, or nil outside the range or on
an empty slot. `readByte` and `writeByte` decode with the instance's own `turbo`.

| Reg | Name | Original read / write | Turbo differences |
|---|---|---|---|
| 0 | transmit status | write-1-to-clear under mask $0F | clear mask $BE |
| 1 | transmit mask | stored & $AF | stored & $BE |
| 2 | receive status | write-1-to-clear under mask $8F | clear mask $DF; **reading** throws `BusError` while transmit mode has neither bit 1 nor bit 2 set **[compat]** |
| 3 | receive mask | stored & $9F | stored & $DF |
| 4 | transmit mode | stored as written; sets `modeWritten` | same |
| 5 | receive mode | stored as written; sets `modeWritten` | same |
| 6 | reset control | reads back the last byte written | reads $80 while held in reset, plus $40 when transmit mode bit 2 is set and no `network` is attached |
| 7 | saved nibble | reads 0 | reads `savedNibble & $0F` |
| 8–13 | station address bytes 0–5 | read/write | same |
| 14 | auxiliary | read/write latch | reads 0 (writes still stored) |
| 15 | — | reads 0, writes ignored | same |

Writing register 6: the byte is remembered; if it has bit 7 the chip resets (4.3), otherwise
it leaves the held state. Writes to 7 and 15 do nothing.

Reading an address that does not decode throws `BusError(address, write: false)`. Writing
one is silently ignored and the interrupt lines are not recomputed. Every decoded write ends
by recomputing the interrupt lines (4.2).

### 4.2 Status bits and interrupts

| Register | Bit | Set when |
|---|---|---|
| transmit status | $80 | transmitter ready (power-on value; on turbo also after each successful transmit chunk) |
| transmit status | $40 | a received frame is waiting to be delivered to memory; while set, nothing is transmitted |
| transmit status | $20 | a looped-back frame was delivered |
| transmit status | $08 | transmit aborted (DMA stopped mid-frame or bus exception) |
| transmit status | $02 | transmit attempted with no link (no carrier) |
| receive status | $80 | a frame was fully delivered |
| receive status | $01 | a frame arrived but the DMA took none of it (overflow) |

`transmitInterrupt` is set exactly when transmit status & transmit mask ≠ 0, and
`receiveInterrupt` exactly when receive status & receive mask ≠ 0; both are otherwise
cleared.

### 4.3 Power-on and reset

**`init()`**: transmit status $80, every other register 0, station address zero, held in
reset, nothing queued, the adaptive poll interval at 500. `turbo` and `megabitsPerSecond`
are plain properties; setting `turbo` after `init` does not change the registers until the
next reset.

**`reset(interrupts:)`**: held in reset; any partly gathered transmit frame and any pending
received frame are dropped; the poll hold-off is cancelled; the poll interval returns to 500;
transmit status becomes $80 (original) or 0 (turbo); receive status 0; interrupt lines
recomputed. Masks, modes, station address, latches and `modeWritten` are kept.

### 4.4 Link

`link(twistedPair:)` reports what the transmit path is connected to; the host passes whether
its board has selected the twisted-pair port.

| Board | Rule, first match wins |
|---|---|
| turbo | transmit mode bit 1 set → loopback; bit 2 set and a network attached → twisted pair; otherwise disconnected (`twistedPair` argument ignored) |
| original | argument true → twisted pair if a network is attached, else disconnected; transmit mode bit 1 **clear** → loopback; otherwise disconnected |

### 4.5 Receive address filter

A frame shorter than 6 bytes is never accepted. Let D be its first six bytes, "broadcast"
mean D is all $FF, and S the station address.

Turbo (receive mode R):
- R bit 7 clear → reject;
- R bit 0 set → accept everything;
- broadcast → accept;
- R bit 1 set and D = S → accept; otherwise reject.

Original (receive mode R):
- R & 3 = 0 → reject everything; R & 3 = 3 → accept everything;
- broadcast → accept;
- D matches S in the first five bytes if R bit 4 is set, else in all six → accept;
- R & 3 = 1: accept if D is multicast (D[0] bit 0) and D[0] & $FE = S[0] and
  D[1], D[2] = S[1], S[2];
- R & 3 = 2: accept if D is multicast.

### 4.6 Taking in a frame

A frame (from the network or looped back) is considered only while no received frame is
pending. If the filter rejects it, it is thrown away. If accepted, it becomes the pending
frame with zero bytes appended: 64 − length of them for frames shorter than 60 bytes,
otherwise 4 (a stand-in for the FCS, and minimum-length padding). **[compat]** Transmit
status $40 is set.

### 4.7 One `io` call

If the chip is held in reset, `io` returns nil and does nothing else. Otherwise, in this order:

**(a) Network poll** — only when nothing is pending and `link` is twisted pair.
If `megabitsPerSecond` > 10 and the DMA is not armed, the chip holds off polling for 500 µs
measured from the first call that found it so (time differences wrap as unsigned 64-bit);
while holding it does not poll. Once 500 µs have passed, or if the speed is 10 or the DMA is
armed, the hold-off is cancelled and the chip calls `network.receive()` repeatedly, at most
256 times, stopping when it returns nil or when a frame has been accepted. Every frame
received (accepted or not) counts as activity.

**(b) Receive step** — if a frame is pending, offer it to `dma.ethernetReceive`.
- If the position did not move: receive status gets $01; on turbo, receive mode bit 7 is also
  cleared (the receiver switches itself off) **[compat]**. The frame is dropped and
  transmit status $40 cleared. Not activity.
- If it moved but the frame is not finished: the frame stays pending (later offers use
  `endOfChain: true`). Activity.
- If it reached the end: receive status gets $80, and transmit status $20 too if `link` is
  loopback. The frame is dropped, $40 cleared. Activity.

**(c) Transmit step** — only if transmit status $40 is clear and the transmitter is enabled
(turbo: transmit mode bit 7; original: transmit status bit 7). Call `dma.ethernetTransmit`
with the chip's gathering buffer.
- nil: if the buffer held bytes, set transmit status $08 and empty it. Not activity.
- `transmitBusException` is true afterwards: set $08, empty the buffer. Not activity.
- nothing was appended: not activity.
- Otherwise (activity): original boards first clear transmit status $20 and $10. Then:
  - link disconnected: set $02, discard the buffer.
  - original board: every chunk the DMA delivers ends with 15 bytes of DMA trailer that are
    not frame data. A chunk of 15 bytes or fewer empties the whole buffer (including bytes
    gathered from earlier chunks) and nothing is sent. **[compat]** Otherwise the last 15
    bytes are dropped; if the chunk ended the frame, the buffer is the frame.
  - turbo: no trailer; every chunk is a whole frame regardless of the returned flag.
  - A completed frame is passed to `network.transmit` if the link is twisted pair, or taken
    in as a received frame (4.6, filter applies) if the link is loopback. The buffer empties.
  - Turbo then sets transmit status $80.

**(d)** Recompute the interrupt lines.

**Return value** (microseconds until the next call) **[compat]**:
- speed 10: 40 if a frame is still pending, else 500;
- other speeds, frame pending: max(1, 400 ÷ speed) (integer division);
- otherwise the adaptive interval: set to `pace` if this call had activity, else doubled with
  a ceiling of 500. If a poll hold-off is running, return the larger of that interval and
  (500 − µs since the hold-off began); else the interval.

`pace` is max(1, 5000 ÷ `megabitsPerSecond`). `speeds` lists the network speeds the user
interface offers.

`modeWritten` is set by every write of register 4 or 5 and is never cleared by the chip; the
host clears it.

## 5. How MacXT uses it

`BoardRegisters` owns one `Ethernet`, sets `turbo` and calls `reset` when the board is built
and on a board reset. The bus decoder routes an address to the chip when
`Ethernet.register(address, turbo:)` is non-nil; reads pass the DMA controller's
`ethernetSavedNibble` as `savedNibble` and turn `BusError` into a bus fault with the same
address and direction; writes pass the board interrupt word. `network` is the user-mode
network (`UserNetwork`, a `NetworkAttachment`) or nil when unplugged; `megabitsPerSecond` is
the user's chosen speed from `speeds` (anything else falls back to 10). The board's
twisted-pair selection (a byte written elsewhere on the board) is passed to
`link(twistedPair:)`, and the result to `io` together with the board microsecond counter as
`now`, the `DMAController` (which conforms to `EthernetDMA`) and main memory. The bus
scheduler calls `io` when its Ethernet deadline arrives and uses the returned delay (500 if
nil). When the DMA starts an Ethernet channel or `modeWritten` is set, the board clears both
flags and, above 10 Mbit/s, pulls the next call forward to `pace` µs. The board's media
status byte reports "network attached" from `network != nil`.

## 6. Test vectors

`R(e)` lists the 16 registers read at $02006000+n with `savedNibble` $3A ("BE" = read threw
`BusError`). Mock DMA: armed, takes all offered bytes unless stated, transmit chunks scripted.
Other interrupt bits must survive.

| # | Steps | Expected |
|---|---|---|
| 1 | `register` of $02006000, $0200600F, $02006010, $0200601F, $02006020, $02006FFF, $02005FFF, $02007000 (original / turbo) | 0/0, 15/15, nil/0, nil/15, 0/0, nil/15, nil/nil, nil/nil |
| 2 | `init()`: R; `pace`; `speeds` | `80` then fifteen `00`; 500; [10, 100, 1000, 2500] |
| 3 | turbo = true, `reset`: R | `00 00 BE 00 00 00 80 0A 00…` |
| 4 | original: write $FF to 1, 3, 14; $5A to 6; $FF to 4: R; interrupts; `modeWritten`; then $FF to 0 and 2: R | `80 AF 00 9F FF 00 5A 00 00 00 00 00 00 00 FF 00`; $400; true; unchanged |
| 5 | as 4 on turbo | `80 BE 00 DF FF 00 40 0A 00… 00` (reg 14 reads 0); $400; then transmit status `00`, interrupts 0 |
| 6 | interrupts $4000_0001; write $80 to reg 1; then $00; then $80 to $02006011 | $4000_0401; $4000_0001; $4000_0001 and transmit mask still 0 |
| 7 | original read $02006010; turbo (transmit mode 0) read $02006012 | `BusError` address $02006010 / $02006012, write false |
| 8 | turbo: transmit mode $04, reg 6; write 0 to reg 6, reg 6; attach network, reg 6 | $C0; $40; $00 |
| 9 | `link`: original mode 0 → (tp false) loopback, (tp true, no net) disconnected, (tp true, net) twisted pair; original mode 2, tp false → disconnected; turbo mode 2 → loopback always; turbo mode 4: net → twisted pair, none → disconnected; turbo mode 0 → disconnected | as stated |
| 10 | `io` on a chip still held in reset | nil |
| 11 | original: rx mode 3, rx mask $80, tx mask $20, release; DMA chunk = bytes 1…35, end; `io` loopback at 0; `io` at 500 | first returns 40, R starts `C0 20 00 80`; second returns 500, R starts `A0 20 80 80`, interrupts $600, DMA got 64 bytes: 1…20 then 44 zeros, offered once with `endOfChain` false |
| 12 | broadcast 8-byte frame from the network, tx mode 4, rx mode $83, released, DMA takes nothing; `io` twisted pair (original / turbo) | 500; receive status $01; rx mode stays $83 / becomes $03 |
| 13 | 100 Mbit/s, rx mode 2, broadcast frame of 100 bytes, DMA takes 40 per call; `io` at 0, 10, 20, 30 | returns 4, 4, 50, 100; offers at positions 0/40/80 of a 104-byte frame with `endOfChain` false/true/true; `receive()` called twice in total |
| 14 | original, tx mode 2, released, chunk of 40 bytes with end; `io` with `link(twistedPair: false)` | 500; transmit status $82 |
| 15 | original, network, twisted pair; chunks (len, end): (30,F),(25,T),(15,T),(20,F),(10,T),(16,T), one per `io` | after 2nd: one frame sent = 1…15, 101…110; 3rd, 4th, 5th send nothing; 6th sends [1] |
| 16 | turbo, tx mode $84, network, not reset; chunk 1…20 not-end; `io` | frame of 20 bytes sent; transmit status $80 |
| 17 | original: chunk 30 bytes not-end, then DMA returns nil | transmit status $88 |
| 18 | original: chunk 30 bytes with end, `transmitBusException` true | returns 500; transmit status $88; nothing sent |
| 19 | original, 1000 Mbit/s, rx mode $82, network delivers one 7-byte frame 01 02 03 04 05 06 07 (multicast, accepted and delivered in the first call), then nothing; nine `io` calls at t = 0…8 | 5, 10, 20, 40, 80, 160, 320, 500, 500; `receive()` called 9 times |
| 20 | `pace` for 10, 100, 1000, 2500, 7 | 500, 50, 5, 2, 714 |
| 21 | 100 Mbit/s, DMA not armed, network attached, released; `io` at 1000, 1100, 1499, 1500, 1600 | all return 500; `receive()` first called at 1500 |
| 22 | 1000 Mbit/s, rx mode 3, 100-byte frame, DMA takes 50; one `io` | returns 1; transmit status $C0 |
| 23 | filter, S = 02 11 22 33 44 55: original mode 1 vs 03 11 22 09 09 09 / 05 63 58…; mode 2 vs 05 63 58…; mode 1 vs 02 11 22 33 44 00 without/with bit 4 ($01/$11); mode 0 vs broadcast; mode 3 vs a 5-byte frame | accept / reject; accept; reject / accept; reject; reject |
| 24 | turbo filter: $80 broadcast; $80 own; $82 own; $81 anything; $03 broadcast; $82 vs 03 11 22 33 44 55 | accept, reject, accept, accept, reject, reject |

## 7. Not modelled

CRC generation and checking (the appended FCS is four zero bytes), collisions, retries and
back-off, the chip's internal FIFOs and real media timing, transmit status bits other than
those in 4.2, receive errors other than overflow, statistics, the thin-wire port as a separate
medium, hash-based multicast filtering.
