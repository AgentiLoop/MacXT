# MB8795Ethernet — Behavioural Specification (re-derived December 2026)

Subject: the module `MB8795Ethernet` of `Packages/MacXTChips`: the Ethernet controller of a
NeXT board — Fujitsu's MB8795B on the NeXTcube and the NeXTstation Color, and the controller
of the two turbo boards, which answers at the same sixteen registers — with the choice of
where its frames go and the hand-over of frames to the DMA channels and to the host's network.

This document replaces the specification that was taken from the earlier code. Its rules come
from these places, and each rule says which:

- **[manual]** Fujitsu, *MB8795B Ethernet Data Link Controller* data sheet, in Fujitsu's 1987
  data book of 8/16-bit microprocessors and peripherals, from page 5-22 (held).
- **[NetBSD]** NetBSD's next68k port: `dev/mb8795reg.h`, `dev/mb8795.c`, `dev/if_xe.c`,
  `dev/nextdma.c`, `dev/bmapreg.h` (BSD licence).
- **[ROM]** the code of NeXT's ROMs, read with `m68k-elf-objdump`: the network start code of
  Rev 3.3 v74 from `$01008E5E`, and of Rev 2.5 v66 from `$01007C60`. Addresses are the ROM's.
- **[measured]** what the ROMs and the kernels were seen to do: Part 4.
- **[MacXT]** MacXT's own choice, where the hardware leaves one open (time, above all).

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant; `$` marks hexadecimal; times are microseconds.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/MB8795Ethernet/Ethernet.swift` | The protocols `EthernetDMA` and `NetworkAttachment` and the value type `Ethernet`: registers, link, one pass. |
| `Sources/MB8795Ethernet/StatusPin.swift` | `StatusPin`: a status register, its mask and its interrupt (3.1, 3.3). |
| `Sources/MB8795Ethernet/AddressMatch.swift` | `AddressMatch`: the receive mode, the node address and 3.5. |
| `Sources/MB8795Ethernet/FrameCheck.swift` | `FrameCheck`: padding and the CRC (3.6). |
| `Sources/MB8795Ethernet/Pacing.swift` | `Pacing`: the time between passes (3.8). |
| `Sources/MB8795Ethernet/FrameLine.swift` | `FrameLine`: the frames waiting for the guest (at most 512) and the counts, for whatever is a `NetworkAttachment`: the built-in network and the bridge. |
| `Tests/MB8795EthernetTests` | Part 5. |

It depends on nothing. The machine gives it the DMA channels, the host's network, the board's
kind and the speed of the link.

## Part 2 — Public interface

```
public protocol EthernetDMA {
    var rxArmed: Bool { get }
    var txFault: Bool { get }
    var rxFault: Bool { get }                      // false by default
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}
public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}
public final class FrameLine: Sendable {
    public static let capacity = 512
    public init()
    public var counts: (sent: Int, received: Int) { get }
    public func countSent()
    public func append(_ frame: [UInt8])          // lost when 512 wait
    public func take() -> [UInt8]?                // the oldest; counts it as received
}
public struct Ethernet {
    public enum Link { case disconnected, loopback, twistedPair }
    public static let speeds = [10, 100, 1000, 2500]
    public static let rxIRQ: UInt32 = 0x0000_0200
    public static let txIRQ: UInt32 = 0x0000_0400
    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond: Int             // 10
    public var modeWritten = false
    public init()
    public static func register(_ address: UInt32) -> UInt32?
    public mutating func reset(interrupts: inout UInt32)
    public func readByte(at address: UInt32) -> UInt8?
    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32)
    public func link(twistedPair: Bool) -> Link
    public var pace: Int { get }
    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                              ram: inout [UInt8], interrupts: inout UInt32) throws -> Int?
}
```

- `EthernetDMA`: `rxArmed` — the receive channel has a buffer ready and one after it;
  `txFault`, `rxFault` — the transmit or the receive channel stopped on a bus error. `ethernetReceive` stores what it has
  room for of `bytes` from `position` on and moves `position` by that much. `ethernetTransmit`
  appends the bytes of the channel's current buffer: nil if the channel is not enabled, true
  if the buffer was flagged as the end of a packet, false otherwise.
- `NetworkAttachment`: frames without their CRC. `receive` gives the next frame waiting, or nil.
- `network` nil means nothing is attached to the twisted pair connector.
- `interrupts` is the board's interrupt status word; the module owns bits `rxIRQ` and `txIRQ`.
- `readByte` answers nil where the controller does not answer: a bus error to the processor.
- `readByte` and `writeByte` take an address `register(_:)` answered for.

## Part 3 — Behaviour

### 3.1 Registers

Sixteen bytes at `$02006000` [NetBSD `NEXT_P_ENET`]; `register` answers the offset 0–15 for
those addresses and nil for any other. The block is not repeated [measured, 4.4].

| Offset | Read | Write |
|---|---|---|
| 0 transmit status | bit 7 ready for packet; bit 6 net busy (a frame is at the receiver, 3.6); bit 5 transmitted packet was received; bit 4 shorted; bit 3 underflow; bit 2 collision; bit 1 16 collisions; bit 0 parity error [manual] | MB8795B: a 1 clears bits 3–0, the others are not written [manual]. Turbo: a 1 clears any bit, ready among them [ROM `$01009390`; measured 4.4] |
| 1 transmit mask | as written | MB8795B: bits 7, 5, 3–0; bits 6 and 4 are "no bit, read as 0" [manual]. Turbo: all eight [measured: the kernels write `$8E`] |
| 2 receive status | bit 7 packet OK; bit 0 overflow [manual]. Turbo with neither bit 1 nor bit 2 of the transmit mode set: not answered (3.4) | MB8795B: a 1 clears bits 7 and 3–0 [manual]. Turbo: any bit |
| 3 receive mask | as written | MB8795B: bits 7, 4–0; bits 6 and 5 are "no bit" [manual]. Turbo: all eight [measured: the kernels write `$41`] |
| 4 transmit mode | as kept | MB8795B: bits 3–0 are kept; bits 7–4 are the count of collisions, read only, and read 0 [manual]. Turbo: all eight are kept; bit 7 starts a transmission [NetBSD `MB8795_TXMODE_TURBOSTART`; ROM `$01009422`], bit 2 selects the twisted pair [ROM `$01008F96`], bit 1 loops back [measured, 4.3] |
| 5 receive mode | as written | all eight are kept; bits 1–0 are the address match mode, bit 4 the address size (3.5) [manual] |
| 6 reset | MB8795B: 0 (write only [manual]). Turbo: `$40` while bit 2 of the transmit mode is set and no network is attached, else 0 [ROM `$010094E8`; measured 4.4] | bit 7 set: reset (3.2) and hold; clear: let go [manual] |
| 7, 15 count of transmitted bits | 0 | ignored |
| 8–13 node address | as written | kept [manual] |
| 14 | 0 | ignored |

Writing register 4 or 5 sets `modeWritten`.

### 3.2 Reset

`init()` is the chip held in reset. `reset`, and a write of bit 7 to register 6, give up the
frame being sent and the frame being received, set the transmit status to ready alone and the
receive status to 0, and hold the chip: `io` moves nothing and answers nil until register 6 is
written with bit 7 clear. A write to register 6 leaves masks, modes and the node address as
they are: "after power up the software should first initialize all the modes and masks, and
then clear the reset" [manual].

`reset` is the board's reset, and the app's Reset of a running machine: it also sets both
masks, both modes and the node address to 0, as `init()` has them **[MacXT]**. The data sheet
does not say what they hold after power up; what is needed is that nothing of the system that
ran before is left. The turbo boards' software lets the chip go at once and writes masks and
modes after (4.1): with the masks and modes of the system before, a frame was taken and the
interrupt came while NeXTSTEP 3.3 was fitting `en0`, which ended in "unexpected kernel page
fault" at `$44` [measured: 84 of 239 starts after a reset on a NeXTcube Turbo with a network,
none of 190 without one; none of 217 with this and 3.8's unheard frames].

While the chip is held, each `io` takes what the network has and drops it (3.8).

What the turbo boards' controller shows in its transmit status after a reset is **[assumed]**
the same: their ROM and kernels write `$FF` to it before they read it.

### 3.3 Interrupts

After every write and every pass: `txIRQ` is set if a bit of the transmit status as kept
(without net busy) is set together with its mask bit, else cleared; `rxIRQ` likewise for the
receive status and its mask [manual: the masks "define the signal at TINT" and "RINT"].

### 3.4 Where frames go

`link(twistedPair:)`:

- MB8795B. `twistedPair` is the connector the board has selected outside the chip [NetBSD
  `BMAP_DATA_UTPENABLE`]. With it selected: `.twistedPair` if a network is attached, else
  `.disconnected`, whatever bit 1 of the transmit mode says [ROM: the non-turbo branch selects
  the twisted pair and clears bit 1, `$01008F66`–`$01008F90`; measured: the kernels send with it
  clear]. With the other connector: `.loopback` while bit 1 is clear — its complement is the
  LBC pin, "intended to control the loopback function of the encoder/decoder" [manual] — else
  `.disconnected`: nothing is attached to that connector [MacXT].
- Turbo: `.loopback` if bit 1 of the transmit mode is set; else, if bit 2 is set,
  `.twistedPair` with a network attached and `.disconnected` without; else `.disconnected`.

With neither bit set a turbo board is on its other connector, and a read of the receive status
is not answered. The ROM uses exactly that: finding no link on the twisted pair (register 6
bit 6) it clears bit 2, waits (its delay routine, with 500000), and reads the receive status up
to ten times, with a delay of 1000 between, through a routine that survives a bus error; if no
read is answered it sets bit 2 again [ROM `$010094DE`–`$0100955C`, the probe at `$01008E0A`, the
read at `$0100237A`]. In
loopback the ROM's test reads the register directly, so it is answered there [measured].

### 3.5 Address match [manual, Receive Mode]

A frame of fewer than six bytes is not taken. Otherwise by bits 1–0 of the receive mode:

- 0: no frame.
- 3: every frame.
- 1 and 2: a frame whose first six bytes are the node address (five, when bit 4, "address
  size", is set); the broadcast address; and a multicast frame (bit 0 of its first byte set) —
  in mode 2 every one, in mode 1 those "which match the first three bytes of the Node ID", the
  multicast bit apart.

The turbo boards' controller is given the same modes [NetBSD writes it `MB8795_RXMODE_TEST`
with `NORMAL` or `MULTICAST`; measured: the ROM writes `$82`, the kernels `$A2`]. Bit 7 of the
mode is there the receiver's enable, which the controller takes away by itself and the software
sets again when it finds it clear [ROM `$01009136`–`$01009176`; NetBSD `if_xe.c`]. The module
leaves the bit as written and does not look at it: no mode other than 0 was seen written
without it, and the guests behave the same either way [measured, 4.4].

A frame the transmitter sends in loopback passes the same match.

### 3.6 Receiving

One frame at a time is at the receiver. A frame that arrives while another is there, or that
the match refuses, is dropped. A frame taken is extended with zero bytes to 60 if it is
shorter, and the four bytes of its CRC follow it, which the boards hand to the host with the
frame [NetBSD `mb8795.c`: "CRC is included with the packet; trim it"; measured 4.4]. The CRC is
IEEE 802.3's (3.2.8) over the padded frame, least significant byte first. No guest was seen to
look at it [measured].

On each pass the frame is offered to `ethernetReceive` from where the last pass left off.

- No byte taken: overflow (receive status bit 0); the frame is dropped.
- All taken: packet OK (bit 7); if the link is `.loopback`, also "transmitted packet was
  received" (transmit status bit 5) [manual]. The receiver is free.
- Otherwise the frame stays, and net busy reads 1.

### 3.7 Transmitting

Nothing is sent while a frame is at the receiver. The MB8795B sends while its ready bit is
set; the turbo boards' controller while bit 7 of its transmit mode is set. Then, on each pass,
`ethernetTransmit` is asked for the channel's buffer.

- It answers nil, or the channel has faulted: if bytes of a frame were already taken, or on a
  fault, underflow (transmit status bit 3) [manual]. What was taken is dropped.
- It brings no bytes: nothing.
- It brings bytes. On the MB8795B bits 5 and 4 of the status are cleared ("cleared as each
  transmission begins" [manual]) and the last 15 bytes of the buffer are taken off: on these
  boards the channel's limit is written 15 bytes behind the data, with bit 31 as the end of
  the packet [ROM `$010093F6`–`$010093FE`, Rev 2.5 `$01007FC2`; NetBSD `nextdma.c`]. Then:
  - link `.disconnected`: 16 collisions (bit 1) [manual]; the frame is dropped;
  - else, on the MB8795B, a buffer not flagged as the end stays for the next to follow it;
  - else the frame goes: to the network on `.twistedPair`, to the chip's own receiver on
    `.loopback`. On the turbo boards every buffer is a whole frame [measured: their channel's
    limit carries no flag; ROM `$010093EC`].
  On the turbo boards ready is then set, whatever became of the frame [ROM: it waits for
  bit 7 and then looks at bit 1, `$0100945C`–`$01009476`].

### 3.8 Time [MacXT]

The chip is driven in passes; `io` is one, and answers how long until the next. A real frame
takes its length on the wire; here it moves at once, and the passes are spaced so that no more
frames arrive than a wire of the chosen speed could carry.

- wire(n) = max(1, (n + 20) × 8 ÷ `megabitsPerSecond`), the 20 being the eight bytes before a
  frame and the twelve byte times of silence after it. `pace` = wire(1518): 1230, 123, 12, 4
  for 10, 100, 1000 and 2500.
- A pass, when the chip is not held: (1) if the receiver is free and the link is
  `.twistedPair` and `rxFault` is false, frames are taken from the network until one passes the match, at most 256;
  (2) receive, 3.6; (3) transmit, 3.7; (4) interrupts, 3.3.
- Frames nobody hears: a pass while the chip is held, or with a link other than
  `.twistedPair`, takes what the network has, at most 256 frames, and drops it. A receiver
  that is held or has no link hears nothing; the frames are not kept for the moment it is
  let go.
- Above 10 Mb, while `rxArmed` is false, step 1 is left out until 500 have passed since the
  first pass that found it so: a fast link is not emptied into a channel with no buffer.
- The answer: wire(64) while a frame stays at the receiver. Otherwise `pace` if this pass took
  a frame from the network, moved bytes of one, or sent a buffer; else twice the last answer
  of this kind, up to the larger of `pace` and 500 (the first after a reset counts from 500).
  While step 1 is being left out, not less than what remains of the 500.

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every read and write of the sixteen registers with its
value, every buffer the transmit channel gave, every frame out and in with its link. Runs:
the ROM alone at its monitor (system test), a start from the network (`en`), NeXTSTEP 3.3 and
OPENSTEP 4.2 with and without a network, on the NeXTcube, NeXTstation Color, NeXTcube Turbo
and NeXTstation Turbo Color; 300 to 900 million instructions each. Raw logs:
`~/Documents/MacXT-provenance/evidence/en`.

### 4.1 What the guests do

| | Rev 2.5 ROM and kernels (MB8795B) | Rev 3.3 ROM and kernels (turbo) |
|---|---|---|
| written | 0: `$FF`; 1: 0, 4; 2: `$FF`; 3: 0; 4: 0, 2; 5: 0, 1, 2; 6: `$80`, 0; 8–13 | 0: `$FF`; 1: 0, `$8E`; 2: `$FF`; 3: 0, `$41`; 4: 0, 4, 6, 2, `$82`, `$84`; 5: `$80`, `$82`, `$A2`, `$A1`; 6: `$80`, 0; 8–13 |
| read | 0, 2, 4 | 0, 2, 4, 5, 6, 7 |
| reset | `$80` to 6, masks, modes and address, then 0 to 6 | `$80` to 6 and 0 to 6 at once, then the rest |
| a frame out | limit = end + 15 with bit 31; one buffer | limit = end; mode `$84`, then 4 again when ready shows |

No register outside the sixteen is touched. The kernels of the boards that are not turbo first
send with bit 1 set and the other connector selected, get 16 collisions twelve times, and
then select the twisted pair and clear bit 1 (seen with a network attached). The turbo kernels
with no network read `$40`
at register 6, clear bit 2, read the receive status ten times without an answer, and set bit 2
again, six times over in a NeXTSTEP start.

### 4.2 The ROM's network start code

Rev 3.3 v74 tests a field that it sets to 313 for machine types 0 to 3 — the boards that are
not turbo (`$01000D1A`–`$01000D44`; the types are NetBSD's `nextrom.h`) — and so carries both
controllers' handling side by side:

| | field = 313 | otherwise (turbo) |
|---|---|---|
| start (`$01008F06`) | reset held until modes, masks and address are written (`$010090DC`) | reset let go at once |
| transmit mode | 2, then bit 1 cleared with the twisted pair selected | 0, then bit 2 set and a delay of 500000 |
| receive mode | 0 | `$80` |
| receive poll (`$01009136`) | — | bit 7 of the receive mode clear: `$FF` to the receive status, bit 7 set again |
| send (`$01009388`) | waits for ready ("en_write: tx not ready"), `$FF` to the status; limit = end + 15 with bit 31 | `$FF` to the status; limit = end; bit 7 of the transmit mode set; waits for ready; bit 7 cleared |
| after a send that did not go | the other connector selected in the board's register, and bit 1 changed with it | register 6 bit 6 tested; bit 2 cleared and the receive status probed, 3.4 |
| a frame's length | saved limit of the channel − buffer | saved limit read at `$02004050` − buffer |

The code reads and writes registers 2, 3 and 5 through routines that survive a bus error and
try up to fifteen times ("enreg_read failed", "enreg_write failed").

### 4.3 The ROM's test

NeXT's *System Test Error Codes* names the Ethernet steps: 71 couldn't set physical address,
72 couldn't drain DMA receive buffer, 73 physical packet not received, 74 physical packet was
garbled, 75 received a packet with wrong address, 76 broadcast packet not received, 77
broadcast packet was garbled. Logged, the test is three frames of 1500 bytes in loopback
(MB8795B: transmit mode 0 with the other connector; turbo: transmit mode 2, started with
`$82`), receive mode 2 (`$82`): one to the node address, which must come back; one after the
node address's last byte was changed, which must not; one to the broadcast address, which
must. So the test needs the address match, the 15 bytes, loopback into the receiver, and
packet OK. Both ROMs pass it on the four boards.

### 4.4 One rule at a time

Each rule of the earlier module was taken out or changed by itself and the runs repeated.

| Changed | Outcome |
|---|---|
| no four bytes after a received frame | NeXTSTEP with a network stops at "No response from network configuration server", on both kinds of board |
| the 15 bytes not taken off (MB8795B) | "System test failed. Error code 74." |
| no 16 collisions | the Rev 2.5 ROM's start from the network stays at "Requesting BOOTP information." (3 frames out where there were 10). No difference seen on the turbo boards |
| MB8795B not ready after a reset; or its ready cleared by a written 1 | no frame is ever sent |
| turbo: ready not cleared by a written 1 | "System test failed. Error code 76."; NeXTSTEP sends 2 frames where it sent 208 |
| turbo: ready not set when a frame has gone | the ROM's test had not ended after 300 million instructions |
| turbo: register 6 never `$40` | NeXTSTEP with no network stops at "No response from network configuration server" |
| turbo: receive status always answered | same pictures; with no network the kernel then keeps sending with bit 2 clear (mode `$80`) instead of going back to the twisted pair |
| turbo: register 6 shows bit 7 while held in reset | same without it |
| turbo: transmit status 0 after a reset | same with ready |
| turbo: bit 7 of the receive mode cleared after an overflow; frames only taken with it set | same without either |
| turbo: its own match (bit 0 every frame, bit 1 the node address, broadcast always) | same with the MB8795B's modes |
| the block repeated every 32 bytes (16 on turbo) | same with the sixteen registers once |
| net busy; "transmitted packet was received" | same without; kept, they are the data sheet's |
| a pass every 500 µs, 40 µs while a frame comes in | same with other values (3.8) |

"Same" is the same picture at the end of the run, but for the clock and a blinking cursor, and
the same number of frames out and in where the run has a network (within the few that differ
from one run to the next with a network).

### 4.5 The earlier model and this one

Gone: the repeats of the block; bit 7 in a turbo read of register 6; the turbo transmit status
of 0 after a reset; the masks `$BE` and `$DF` on turbo writes; the turbo boards' own address
match and the clearing of receive mode bit 7; the stored bytes at 6, 7, 14 and the stored
upper half of the MB8795B's transmit mode; the pass every 500 µs and 40 µs.

Kept with its reason found: the receive status not answered on a turbo board's other
connector — it changed no picture, but the ROM's code shows it is what the board does, and a
kernel that is answered there leaves the twisted pair.

Compared with the earlier module, final code, 22 runs: the monitor and the network start on
the four boards end with the same picture pixel for pixel; the six starts without a network
the same or 15 pixels of cursor apart; the eight with a network the same but for the clock, the
cursor and, in one, a line of the console that also differs between two runs of the earlier
module, with the frames out and in equal within three (OPENSTEP on the NeXTstation Color apart,
which differs from run to run with either module).

### 4.6 Assumed

- The turbo controller's transmit status after a reset (3.2).
- Masks, modes and node address of 0 after a board reset (3.2).
- What the turbo controller does with receive mode bits 6–2 (the kernels set bit 5).
- That a turbo board's receive status is answered whenever bit 1 or bit 2 of the transmit mode
  is set; the ROM shows only that it is not with both clear and no cable.

## Part 5 — Tests

`EthernetTests.swift`: the MB8795B's registers by the data sheet; nothing moves while the
reset latch is set; a board reset leaves no mask, mode or address and frames that come
meanwhile are not kept; where frames go, on both kinds of board; the turbo receive status not
answered on the other connector; the Rev 2.5 ROM's loopback frame through a channel that takes
40 bytes a pass; a frame in two buffers; 16 collisions and underflow; overflow; the Rev 3.3
ROM's loopback sequence on a turbo board; padding and the four bytes; the time between passes
at the four speeds; a fast link waiting for receive buffers.

`ReceiveFilterTests.swift`: every receive mode byte against sixteen destination addresses and
two node addresses, on both kinds of board, checked against 3.5 written out a second time.

`EthernetPartsTests.swift`: the CRC by its definition against the tables at every length from 0
to 140 and the longest; the node address and the two address sizes; the wait for buffers.

Machine-level tests of the registers on the bus, of loopback through the real DMA channels and
of frames to and from a network are in the root `Tests/MacXTTests` (`EthernetTests.swift`,
`TurboBoardTests.swift`, `NetworkTests.swift`).

## Part 6 — Not modelled

- The time a frame takes on the wire: ready is not cleared while the MB8795B sends, and the
  count of transmitted bits reads 0.
- Collisions other than the sixteen of a connector with nothing on it; shorted; parity.
- The CRC is not checked: frames from the host's network come without one; no short packet,
  alignment or CRC error; the receive mode's test, short packet and reset packet bits do nothing.
- The other connector (thin wire) with a network on it.
- The byte the turbo ROM allows for ahead of a received frame (it looks for the address at the
  buffer's second byte and moves the frame down, `$010091D2`–`$0100921C`).
