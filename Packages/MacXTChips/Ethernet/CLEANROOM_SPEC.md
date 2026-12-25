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
- **[MacXT2]** as MacXT2 has it (`EthernetController.swift`, `NeXTMotherboard+DMA.swift`), a
  separate project written from the data sheet and NeXT's ROMs and kernel: when the chip acts (3.8).

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant; `$` marks hexadecimal; times are microseconds.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/MB8795Ethernet/Ethernet.swift` | The protocols `EthernetDMA` and `NetworkAttachment` and the value type `Ethernet`: registers, link, and what it does when the guest starts a transfer or a frame's time on the wire is over. |
| `Sources/MB8795Ethernet/StatusPin.swift` | `StatusPin`: a status register, its mask and its interrupt (3.1, 3.3). |
| `Sources/MB8795Ethernet/AddressMatch.swift` | `AddressMatch`: the receive mode, the node address and 3.5. |
| `Sources/MB8795Ethernet/FrameCheck.swift` | `FrameCheck`: padding and the CRC (3.6). |
| `Sources/MB8795Ethernet/WireTime.swift` | `WireTime`: how long a frame is on the wire (3.8). |
| `Sources/MB8795Ethernet/FrameLine.swift` | `FrameLine`: the frames waiting for the guest (at most 512) and the counts, for whatever is a `NetworkAttachment`: the built-in network and the bridge. |
| `Tests/MB8795EthernetTests` | Part 5. |

It depends on nothing. The machine gives it the DMA channels, the host's network, the board's
kind and the speed of the link.

## Part 2 — Public interface

```
public protocol EthernetDMA {
    var receiveChannelAwaitsItsDriver: Bool { get }
    var txFault: Bool { get }
    var rxFault: Bool { get }                      // false by default
    var rxLimit: UInt32 { get }                    // 0 by default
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
    public enum Link { case nothingAttached, openThinWire, loopback, network }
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
    public static let hostNetworkLookInterval = 1000
    public mutating func attend<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                                  ram: inout [UInt8], interrupts: inout UInt32) throws -> Int
}
```

- `EthernetDMA`: `receiveChannelAwaitsItsDriver` — the receive channel finished a buffer, went on
  with the next and has not been answered (complete and enabled);
  `txFault`, `rxFault` — the transmit or the receive channel stopped on a bus error. `rxLimit` — the
  address after the last byte of the last whole frame the receive channel took (3.6). `ethernetReceive` stores what it has
  room for of `bytes` from `position` on and moves `position` by that much. `ethernetTransmit`
  appends the bytes of the channel's current buffer: nil if the channel is not enabled, true
  if the buffer was flagged as the end of a packet, false otherwise.
- `NetworkAttachment`: frames without their CRC. `receive` gives the next frame waiting, or nil.
- `network` nil means nothing is attached to any connector.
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
| 5 receive mode | as written | all eight are kept; bits 1–0 are the address match mode, bit 4 the address size (3.5) [manual; for the turbo boards NeXT's kernel, 3.5] |
| 6 reset | MB8795B: 0 (write only [manual]). Turbo: `$40` while bit 2 of the transmit mode is set and no network is attached, else 0 [ROM `$010094E8`; measured 4.4] | bit 7 set: reset (3.2) and hold; clear: let go [manual] |
| 7, 15 count of transmitted bits | 0. Turbo, register 7: the lowest four bits of the address at which the last frame received ended (3.6) [kernel `_dma_intr`, `_en_recv`] | ignored |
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

After every write and every `attend`: `txIRQ` is set if a bit of the transmit status as kept
(without net busy) is set together with its mask bit, else cleared; `rxIRQ` likewise for the
receive status and its mask [manual: the masks "define the signal at TINT" and "RINT"].

### 3.4 Where frames go

`link(twistedPair:)`:

- MB8795B. `twistedPair` is the connector the board has selected outside the chip [NetBSD
  `BMAP_DATA_UTPENABLE`]. With the other connector and bit 1 of the transmit mode clear:
  `.loopback` — the bit's complement is the LBC pin, "intended to control the loopback
  function of the encoder/decoder" [manual]. Otherwise `.network` if a network is attached and
  without one `.nothingAttached` on the twisted pair and `.openThinWire` on the other
  connector, whose cable has no terminators then: the network is on whichever connector the software uses
  [MacXT2, which sends every frame that is not looped back to its network]. On the twisted
  pair bit 1 does nothing [ROM: the non-turbo branch selects the twisted pair and clears bit
  1, `$01008F66`–`$01008F90`; measured: the kernels send with it clear].
- Turbo: `.loopback` if bit 1 of the transmit mode is set; else, if bit 2 is set,
  `.network` with a network attached and `.nothingAttached` without; else `.nothingAttached`.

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

The turbo boards' controller has the same modes but for mode 1, which there takes every frame
[kernel]. NEXTSTEP 3.3's `_encontrol` gives the two controllers their modes side by side, by the
kind of DMA chip: to receive every frame (`IFCONTROL_RCVPROMISCUOUS`, `$0409CC64`) it writes 3
to the MB8795B and `$A1` to the other; to stop that (`$0409CDE2`) 2 or 1, as there are multicast
addresses or not, and `$A2`; for a multicast address added or removed it writes 2 or 1 to the
MB8795B and nothing to the other, and it sifts multicast frames itself on both
(`_en_accept_multicast`, called for every frame with the group bit at `$0409BFAC`). `_eninit`
writes 0 and then 1 to the MB8795B where it writes `$80` and then `$A2` to the other. So with
bits 1–0 at 0 nothing is taken, at 1 everything, and at 2 what is the board's: its node
address, the broadcast address, and every multicast frame as in the MB8795B's mode 2. (NetBSD
writes `MB8795_RXMODE_TEST` with `NORMAL` or `MULTICAST`, `$81` or `$82`; the ROM writes `$82`.
Until 24 December 2026 mode 1 was the MB8795B's on both, so a NeXT asked to listen to
everything on a turbo board heard only what was for it.) Bit 7 of the mode is there the receiver's
enable, which the controller takes away by itself and the software sets again when it finds it
clear [ROM `$01009136`–`$01009176`; NetBSD `if_xe.c`]. The module leaves the bit as written and
does not look at it: no mode other than 0 was seen written without it, and the guests behave
the same either way [measured, 4.4].

A frame the transmitter sends in loopback passes the same match.

### 3.6 Receiving

One frame at a time is at the receiver. A frame that arrives while another is there, or that
the match refuses, is dropped. A frame taken is extended with zero bytes to 60 if it is
shorter, and the four bytes of its CRC follow it, which the boards hand to the host with the
frame [NetBSD `mb8795.c`: "CRC is included with the packet; trim it"; measured 4.4]. The CRC is
IEEE 802.3's (3.2.8) over the padded frame, least significant byte first. No guest was seen to
look at it [measured].

At each `attend` the frame is offered to `ethernetReceive` from where the last left off.

- No byte taken: overflow (receive status bit 0); the frame is dropped.
- All taken: packet OK (bit 7); if the link is `.loopback`, also "transmitted packet was
  received" (transmit status bit 5) [manual]. The receiver is free.
- Otherwise the frame stays, and net busy reads 1.

When all of a frame is taken on a turbo board, register 7 becomes the lowest four bits of
`rxLimit`, the address after the frame's last byte as the DMA channel has it. NEXTSTEP 3.3's
kernel finds a frame's end with it when the receive channel has stopped: the channel's next
address, which then lies at the end of a quad longword, less sixteen, plus these four bits
[kernel `_dma_intr` `$0407CB2E`–`$0407CB5C`; `_en_recv` `$0409BBCA`–`$0409BBEE`; NeXTDMA's
specification, 3.6]. A board reset makes it 0.

### 3.7 Transmitting

Nothing is sent while a frame is at the receiver. The MB8795B sends while its ready bit is
set; the turbo boards' controller while bit 7 of its transmit mode is set. Then, at each
`attend`, `ethernetTransmit` is asked for the channel's buffer.

- It answers nil, or the channel has faulted: if bytes of a frame were already taken, or on a
  fault, underflow (transmit status bit 3) [manual]. What was taken is dropped.
- It brings no bytes: nothing.
- It brings bytes. On the MB8795B bits 5 and 4 of the status are cleared ("cleared as each
  transmission begins" [manual]) and the last 15 bytes of the buffer are taken off: on these
  boards the channel's limit is written 15 bytes behind the data, with bit 31 as the end of
  the packet [ROM `$010093F6`–`$010093FE`, Rev 2.5 `$01007FC2`; NetBSD `nextdma.c`]. Then:
  - on the MB8795B, a buffer not flagged as the end stays for the next to follow it;
  - else the frame goes: to the network on `.network`, to the chip's own receiver on
    `.loopback`, and to nobody on `.nothingAttached`, which the chip does not report
    [MacXT2]; on `.openThinWire` to nobody, with bit 1, 16 collisions ("Set when the 16th
    collision for a single packet aborts transmission" [manual]). NEXTSTEP 3.3's kernel tests
    that bit on this connector and no other: `_en_tx_dmaintr`, `$0409C632`-`$0409C6BA`, counts an
    error and has `_en_jam` try the twisted pair; without the bit it does so only when nothing
    has been received for over two seconds [kernel; measured, 4.4]. On the turbo boards every buffer is a whole frame [measured: their channel's
    limit carries no flag; ROM `$010093EC`].
  On the turbo boards ready is then set, whatever became of the frame [ROM: it waits for
  bit 7 and then looks at bit 1, `$0100945C`–`$01009476`].

### 3.8 Time [MacXT2, MacXT]

The chip makes no rounds by the clock [MacXT2]. `attend` does what is due, in this order —
transmit (3.7), take the frame the wire has carried here, receive (3.6), interrupts (3.3) —
and the machine calls it at two kinds of moment: at once when the guest has started something
(a CSR of one of the two DMA channels written, or one of the two mode registers), and when the
time `attend` last answered is over.

- wire(n) = max(1, (n + 20) × 8 ÷ `megabitsPerSecond`), the 20 being the eight bytes before a
  frame and the twelve byte times of silence after it [IEEE 802.3]. `pace` = wire(1518): 1230,
  123, 12, 4 for 10, 100, 1000 and 2500 [MacXT: the speeds above 10].
- A frame taken from the network is on the wire until wire(its length) after the frame before
  it reached the receiver, or is there at once if the wire was silent for longer. One frame is
  on the wire at a time; the next is taken from the network when that one has reached the
  receiver.
- A frame on the wire whose time is over reaches the receiver when the receiver is free, the
  receive channel has not faulted, and `receiveChannelAwaitsItsDriver` is false: the wire
  waits, as no real one does, for a driver that has not answered for the frame before
  [MacXT2: "its buffer's end is known only from the channel's saved limit, which a second
  frame would replace"]. There the match (3.5) takes it or lets it go by.
- Frames nobody hears: while the chip is held, or with a link other than `.network`, `attend`
  takes what the network has, at most 256 frames, and drops it with the frame on the wire. The
  frames are not kept for the moment the chip is let go.
- The answer: wire(64) while a frame stays at the receiver or waits on the wire with its time
  over; the time left to a frame on the wire; else `hostNetworkLookInterval`, 1000 [MacXT2:
  its machine looks at its network once in a millisecond of its own time].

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
| no 16 collisions on a connector with nothing on it | with the network only on the twisted pair, as the earlier module had it: the Rev 2.5 ROM's start from the network stays at "Requesting BOOTP information." (3 frames out where there were 10); no difference seen on the turbo boards. With the network on whichever connector is used (24 December 2026, 3.4): the eight starts without a network end with the same picture as before but for the text cursor, and with a network NeXTSTEP on the four boards mounts the shared folder and answers telnet and ping. Without a network NeXTSTEP on the NeXTcube started its system log 13 seconds later without the bit; with it on the open thin wire alone, 3.4 and 3.7, at the same second as before (20:47:15) |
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
| a pass every 500 µs, 40 µs while a frame comes in | same with other values, and with no passes at all (3.8) |

"Same" is the same picture at the end of the run, but for the clock and a blinking cursor, and
the same number of frames out and in where the run has a network (within the few that differ
from one run to the next with a network).

### 4.5 The earlier model and this one

Gone: the repeats of the block; bit 7 in a turbo read of register 6; the turbo transmit status
of 0 after a reset; the masks `$BE` and `$DF` on turbo writes; the turbo boards' own address
match (mode 1 of it is back since 24 December 2026, from NeXT's kernel: 3.5) and the clearing of
receive mode bit 7; the stored bytes at 6, 7, 14 and the stored
upper half of the MB8795B's transmit mode; the pass every 500 µs and 40 µs, and since 24
December 2026 every pass by the clock, the 500 µs a fast link waited for buffers, and the 16
collisions of a connector with nothing on it (a review had found the three to be Previous's;
3.4, 3.7 and 3.8 are MacXT2's way).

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

Looked for again on 24 December 2026: no document on the turbo boards' controller was found.
Fujitsu's data sheet is of the MB8795B alone, and NetBSD's driver has three names for the turbo
boards (`MB8795_TXMODE_TURBOSTART`, `MB8795_TXMODE_TURBO1` and the receive mode's test bit),
which 3.4 and 4.1 already use. The four stay assumed.

### 4.7 MacXT2's controller beside this one

Read on 24 December 2026 for the four rules of 4.6 (`EthernetController.swift`,
`NeXTMotherboard+DMA.swift` of MacXT2, which gives NeXT's ROMs and kernel as its sources).

| Rule of 4.6 | MacXT2 | Its source | Here |
|---|---|---|---|
| turbo transmit status after a reset | 0: ready is only the latch "a frame has gone" | none given for the value | stays ready, assumed: both ROM and kernel write `$FF` first |
| masks, modes and address after a board reset | masks and modes 0; the address is kept | none given | stays |
| turbo receive mode | bit 7 lets the receiver work; bit 0 takes every frame; bit 1 the node address and every address with the group bit | kernel `_encontrol`: `$A1` for every frame, `$A2` back | **taken, as far as the kernel shows it**: mode 1 takes every frame (3.5). Bit 7 is still not looked at, bits 6–2 still do nothing; the kernel never writes the mode without bit 7 |
| when the turbo receive status is answered | always | none given | stays: the ROM's probe shows it is not answered on the other connector |

Found beside them, with NeXT's kernel for it: register 7 and where the receive channel's next
address stops on a turbo board (3.1, 3.6). Without it NEXTSTEP 3.3 on a NeXTcube Turbo and on a
NeXTstation Turbo Color counted one packet "with size smaller than minimum" after its start
(`netstat -s`, one start of each): a scratch build showed one frame, of 346 bytes, coming to a
channel with no buffer to go on with, and one read of register 7 after it, so the kernel took
that frame for sixteen bytes shorter. With it the count is 0, on the four boards, and a file of
1.5 MB copied from the shared folder and back is unchanged on each.

## Part 5 — Tests

`EthernetTests.swift`: the MB8795B's registers by the data sheet; nothing moves while the
reset latch is set; a board reset leaves no mask, mode or address and frames that come
meanwhile are not kept; where frames go, on both kinds of board; the turbo receive status not
answered on the other connector; the Rev 2.5 ROM's loopback frame through a channel that takes
40 bytes at a time; a frame in two buffers; a frame sent to nobody, and underflow; overflow; the
Rev 3.3 ROM's loopback sequence on a turbo board; padding and the four bytes; frames coming no
faster than the wire carries them at the four speeds; the wire waiting for a driver that has
not answered.

`ReceiveFilterTests.swift`: every receive mode byte against sixteen destination addresses and
two node addresses, on both kinds of board, checked against 3.5 written out a second time; the
bytes NeXT's kernel writes each controller for every frame and back.

`EthernetPartsTests.swift`: the CRC by its definition against the tables at every length from 0
to 140 and the longest; the node address and the two address sizes; a frame's time on the wire.

Machine-level tests of the registers on the bus, of loopback through the real DMA channels and
of frames to and from a network are in the root `Tests/MacXTTests` (`EthernetTests.swift`,
`TurboBoardTests.swift`, `NetworkTests.swift`).

## Part 6 — Not modelled

- The time a frame the chip sends takes on the wire: ready is not cleared while the MB8795B
  sends, and the count of transmitted bits reads 0.
- Collisions other than the sixteen of an open thin wire; the time those take; shorted; parity.
- The CRC is not checked: frames from the host's network come without one; no short packet,
  alignment or CRC error; the receive mode's test, short packet and reset packet bits do nothing.
- A network on one connector of an MB8795B board and not on the other; the other connector
  (thin wire) of a turbo board with a network on it.
- The byte the turbo ROM allows for ahead of a received frame (it looks for the address at the
  buffer's second byte and moves the frame down, `$010091D2`–`$0100921C`).
