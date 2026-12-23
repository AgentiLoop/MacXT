# LANBridge — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/LANBridge/` (library product `LANBridge`):
`BPFLink`, which puts the guest's Ethernet straight onto one of the Mac's network
interfaces. The guest's frames leave the Mac unchanged and frames for the guest's own
address come back, so the guest is a machine of its own on the LAN: it gets its address
from the LAN's BOOTP or DHCP server and can be reached from it. Nothing is translated.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `BPFLink.swift` and `LANBridgeTests.swift` (MacXT e66237c) and the places
the application calls it. The internals were written again in December 2026; what changed in
behaviour is in Part 6.
Manual: Apple's `bpf(4)` manual page and `<net/bpf.h>` for the packet filter device, its
requests, the header before each frame read and the filter's instruction set;
`<sys/ioccom.h>` for how a request number is made; `getifaddrs(3)` and `<net/if_dl.h>` for
the list of interfaces; IEEE 802.3 for the two facts about a frame that are used (the
destination address is its first six bytes, and the least significant bit of the first
byte marks a group address). No NeXT document is involved: the link stands where the
board's Ethernet chip expects an attachment (`NetworkAttachment`, module `MB8795Ethernet`
of MacXTChips). Choices that are MacXT's own are marked **[compat]**.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `LANBridge` and test target `LANBridgeTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on `MB8795Ethernet` (package `MacXTChips`), Foundation and Darwin. |
| `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | MIT licence; where the code came from. |
| `Sources/LANBridge/BPFLink.swift` | 112 | `BPFLink`: who may use the device, and when it closes. |
| `Sources/LANBridge/PacketFilter.swift` | 96 | Opening the device, the filter, the frames in what is read. |
| `Tests/LANBridgeTests/LANBridgeTests.swift` | 50 | Swift Testing; see Part 4. |
| `Tests/LANBridgeTests/LinkTests.swift` | 155 | The same, with a pair of sockets in place of the device. |

The queue of waiting frames is `FrameLine` of `MB8795Ethernet`, which the built-in network uses too.

## Part 2 — Public interface (must match exactly)

`public final class BPFLink: NetworkAttachment, Sendable`

| Member | Behaviour |
|---|---|
| `public struct Failure: Error, LocalizedError` | `public let message: String`; `errorDescription` is the message. |
| `public let interface: String` | The interface's name as given. |
| `public var counts: (sent: Int, received: Int)` | Frames written to the interface; frames handed to the guest. |
| `public init(interface: String, address: [UInt8]) throws` | 3.1. |
| `public func transmit(_ frame: [UInt8])` | 3.3. From `NetworkAttachment`. |
| `public func receive() -> [UInt8]?` | 3.4. From `NetworkAttachment`. |
| `public func stop()` | 3.5. Also done when the object goes away. |
| `public static func interfaces() -> [String]` | 3.6. |

Internal, for the tests: `Filter(for:)`, whose `instructions` are `bpf_insn` (3.2);
`PacketFilter.forEachFrame(in:_:)` (3.4); and `BPFLink.init(interface:descriptor:readSize:)`,
which takes over a descriptor that does not block.

`transmit` and `receive` are called from the emulation thread; frames arrive on a dispatch
queue of the link's own; `stop` may be called from any thread.

## Part 3 — Detailed behaviour

### 3.1 init(interface, address)
In this order; each failure throws `Failure` with the message given, and a device that was
opened is closed first.
1. `address` must be six bytes: "An Ethernet address is six bytes."
2. The interface's name must be 1 to 15 UTF-8 bytes: "No such interface: <name>".
3. Open `/dev/bpf0`, `/dev/bpf1`, … up to `/dev/bpf255` for reading and writing, taking the
   first that opens; go on to the next only when one is busy. If none opens: when the
   reason is lack of permission, "No permission for /dev/bpf*. Give your user read and write
   access (Wireshark's ChmodBPF does), or turn bridging off."; else "Could not open a BPF
   device: <the system's reason>".
4. Requests to the device, in this order, each failing with "Bridging to <name>: <what> failed: <the
   system's reason>":

   | Request (`<net/bpf.h>`) | Value | <what> |
   |---|---|---|
   | `BIOCSBLEN` | 512 KB, or the most the Mac allows: its own choice of 4096 bytes is full after two long frames. Only possible before attaching | buffer size |
   | `BIOCSETIF` | the interface's name | attaching |
   | `BIOCIMMEDIATE` | 1: a read returns as soon as a frame is there | immediate mode |
   | `BIOCSHDRCMPLT` | 1: the source address of a frame written is left as the guest set it | complete headers |
   | `BIOCSSEESENT` | 0: frames the link itself sent are not read back | hiding own frames |
   | `BIOCSETF` | the filter of 3.2 | filter |
   | `BIOCPROMISC` | — | promiscuous mode |

   Promiscuous mode is what brings frames addressed to the guest (not to the Mac) to this
   process; the filter then keeps all others away from it.
5. Ask the device's buffer size (`BIOCGBLEN`; "buffer size" as <what>), make the device one
   that does not block ("reading without waiting"), and start reading (3.4) on the queue
   "MacXT bridge <name>" with a buffer of that size, at least 4096 bytes.

### 3.2 The filter
Eight instructions of the classic packet filter, with H the first two bytes of the guest's
address as a 16-bit number and L its last four as a 32-bit number, both most significant
byte first:

| # | Code | If true, skip | If false, skip | k | Meaning |
|---|---|---|---|---|---|
| 0 | $30 | 0 | 0 | 0 | load the byte at 0 (first byte of the destination) |
| 1 | $45 | 4 | 0 | 1 | bit 0 set (a group address): go to 6 |
| 2 | $28 | 0 | 0 | 0 | load the 16 bits at 0 |
| 3 | $15 | 0 | 3 | H | not H: go to 7 |
| 4 | $20 | 0 | 0 | 2 | load the 32 bits at 2 |
| 5 | $15 | 0 | 1 | L | not L: go to 7 |
| 6 | $06 | 0 | 0 | $FFFF | accept the whole frame |
| 7 | $06 | 0 | 0 | 0 | reject |

So a frame is passed exactly when its destination is a group address (broadcast or
multicast) or the guest's own. The guest's chip does its own address matching after that.

### 3.3 transmit(frame)
The frame is written to the device whole, as the guest's chip made it (no padding, no
check sequence added or removed, no look at its addresses). If the system took it, `sent`
goes up by one; if not, or if the link is stopped, the frame is lost and nothing is reported.

### 3.4 Receiving
The device is read when the system says there is something in it (a dispatch read source), and
not otherwise. A read that gives nothing or is interrupted is passed over; any other error
stops the link.
One read gives several frames, each after the device's header (`struct bpf_hdr`: captured
length as 32 bits at offset 8, header length as 16 bits at offset 16, in the Mac's byte
order); the frame is the captured bytes after the header, and the next header begins at
the next multiple of 4 after them. Reading of a buffer stops at a header that does not
fit in what is left (fewer than 18 bytes), whose header length is under 18, or whose frame
would pass the end.

The frames are added to a queue in order, each only if fewer than 512 are waiting, so that a
guest that does not take its frames cannot make the queue grow without end. **[compat]**

`receive()`: the oldest waiting frame, and `received` goes up by one; nil when none waits.
It never blocks.

### 3.5 stop()
Once it has returned, no frame is written: a write under way is waited for, and a later
`transmit` does nothing. Reading ends and then the device is closed, on the link's queue. So
neither side can use the descriptor's number after it is closed, when it may be another
file's. Later calls do nothing. `receive` still hands out frames that were waiting. A link its
owner lets go of without `stop()` does the same.

### 3.6 interfaces()
The names of the Mac's interfaces that have a link-level address of Ethernet type, are up
and are not the loopback, each once, in the order the system lists them ("en0", "en1", …).
Empty when the system gives no list.

### 3.7 How the application uses it
With a network connection chosen (Machine > Network Connection, or `--bridge <name>`), the
application makes a link with that name and the Ethernet address in the machine's ROM
(bytes 8–13 of the ROM file, the address the ROM gives the board:
`Packages/MacXTChips/Clock/CLEANROOM_SPEC.md` 3.2), makes it the machine's network
attachment and keeps it while the machine runs. The user-mode gateway and its
services (WebBrowser, System Info, printing) are then not made. A `Failure`'s message is
shown as the reason the machine did not start.

What must be true of the Mac (MacXTPlus `README.md`, "Bridged Ethernet"): the user needs
read and write access to `/dev/bpf*`, and a Wi-Fi access point normally drops frames from
an address that has not joined it, so the interface should be a wired one.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `filterAcceptsTheGuestAndGroupsOnly` | Eight instructions; for 00:00:0F:00:F3:02, H = $0000 and L = $0F00F302. |
| `refusesABadAddressOrInterface` | A three-byte address and an empty interface name each throw `Failure`. |
| `listsEthernetInterfaces` | The loopback is not in the list. |
| `bridgedARPGetsTheRoutersReply` | Opt-in (`MACXT_BRIDGE_IF`, `MACXT_BRIDGE_ROUTER`, `MACXT_BRIDGE_ADDRESS`; needs access to `/dev/bpf*`): an ARP request from a made-up address brings the router's reply back through the filter. |

| `framesAreFoundInWhatIsRead` | 3.4: frames of several lengths and headers, a buffer cut at every byte, headers that cannot be. |
| `theFilterPassesTheGuestsFramesAndGroups` | 3.2, by running the program: the guest's address, groups, and every address one bit away. |
| `framesGoBothWaysThroughALink` | 3.3, 3.4, the 512-frame limit and the counts. |
| `aFrameSentAfterStopGoesNowhere` | 3.5: frames sent while the link stops never land in files opened just after. |
| `aLinkLetGoOfClosesItsDevice` | 3.5. |

Not covered by a test that runs without the device: the requests of 3.1 step 4. They were
checked as root on a pair of the Mac's virtual interfaces (`feth`; `.agent/tools/real-bridge.swift`). The README records what was tried on a real
interface (Wi-Fi only; no wired link was available).

## Part 5 — Not modelled
More than one guest address (a guest that changes its address after Start is not followed);
VLAN tags; the frame check sequence; any translation of addresses; other systems than
macOS.

## Part 6 — What the new internals changed (December 2026)
- After `stop()` the old link still wrote the guest's frames to its descriptor, which its
  thread closed up to 0.1 s later: a late frame could land in a file opened meanwhile.
- The device's buffer was the Mac's 4096 bytes; frames that came close together could be lost.
- A link let go of without `stop()` stayed for good, held by its thread.
- The thread woke ten times a second with nothing to do.
- `counts` was read without the lock its writers held.
- When the queue was nearly full, a whole read was taken or dropped; now each frame is.
