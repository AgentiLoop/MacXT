# UserModeNetwork — Clean Room II specification

| | |
|---|---|
| Module | `UserModeNetwork` (target in `Packages/MacXTServices/Package.swift`, sources in `UserModeNetwork/Sources/UserModeNetwork/`, depends on `MB8795Ethernet` from `MacXTChips`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the protocol facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word — including the internal names listed there, which
   package and app tests reach through `@testable import`. How state is stored, what private
   helpers exist, how the files are organised, and what anything else is called are yours to
   choose. Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, the app tests in
   section 5 and the headless boots with networking must all agree.
4. Items marked **[compat]** are emulator policy (addresses, names, limits, timers, the
   NetInfo contents, what is answered and what is dropped), not something the RFCs require.
   Reproduce them.

## 2. What the component is

The emulated NeXT has an Ethernet controller. This module is the "wire" it is plugged into: a
private IPv4 network 10.7.4.0/24 whose other end is the Mac, needing no privileges and no
virtual network device. Frames the guest transmits are interpreted; frames for the guest are
put in a queue the controller drains.

| Address | Role |
|---|---|
| 10.7.4.1 | the gateway — the Mac itself. MAC address 02:4D:58:54:00:01. Name `mac`. |
| 10.7.4.53 | the name server (DNS forwarded to the Mac's own name server) |
| 10.7.4.20 | the guest. Name `next`. |
| 10.7.4.255 | the subnet broadcast |

The gateway answers by itself: ARP (RFC 826) for every address but the guest's own; ICMP echo
(RFC 792) for local addresses and ICMP address-mask requests (RFC 950); BOOTP (RFC 951) in the
NeXT vendor form, and the DHCP (RFC 2131/2132) that later systems speak; RIP version 1
(RFC 1058) default-route announcements; NTP (RFC 1305) time; DNS (RFC 1035) for the two local
names, forward and reverse; and Sun RPC (RFC 1057, XDR RFC 1014) for the port mapper,
bootparams WHOAMI and a read-only NetInfo domain — what NeXTSTEP asks for when it starts on a
network.

Everything else leaves through ordinary host sockets (Network.framework): each guest TCP
connection is terminated here — the module speaks TCP to the guest and a plain byte stream to
a host TCP connection — and each guest UDP flow becomes a host UDP socket. Echo requests to
outside addresses use an unprivileged ICMP datagram socket. In-process servers
(`GuestService`) can claim TCP ports on the gateway address.

Internet checksum (RFC 1071): the one's-complement of the one's-complement sum of the data as
big-endian 16-bit words (an odd last byte is the high byte of a word), optionally starting
from an initial sum. For TCP and UDP the initial sum is the pseudo-header: source and
destination address halves, the protocol number and the segment length.

## 3. Public interface (fixed)

```swift
import Foundation
import MB8795Ethernet          // public protocol NetworkAttachment: AnyObject, Sendable {
                               //     func transmit(_ frame: [UInt8]); func receive() -> [UInt8]? }

public protocol GuestService: AnyObject {
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    func received(_ data: Data)
    func drained()
    func closed()
}

public final class UserNetwork: NetworkAttachment, @unchecked Sendable {
    public init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1")
    public func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService)
    public var counts: (sent: Int, received: Int) { get }
    public func transmit(_ frame: [UInt8])
    public func receive() -> [UInt8]?
    public func forward(_ port: ForwardedPort) throws      // 4.14
    public func announce(_ printer: NetworkPrinter)        // 4.12
    public func settle()
    public func stop()

    // Internal, reached by tests through @testable import:
    static let network: UInt32 = 0x0A07_0400, mask: UInt32 = 0xFFFF_FF00
    static let gateway: UInt32 = 0x0A07_0401, nameServer: UInt32 = 0x0A07_0435
    static let guest: UInt32 = 0x0A07_0414, broadcast: UInt32 = 0x0A07_04FF
    static let gatewayMAC: [UInt8] = [0x02, 0x4D, 0x58, 0x54, 0x00, 0x01]
    static let guestName = "next", gatewayName = "mac"
    let queue: DispatchQueue                                   // the network's serial queue
    static func checksum<Bytes: Sequence>(_ data: Bytes, sum initial: UInt32 = 0) -> UInt16
        where Bytes.Element == UInt8
    static func pseudoSum(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32
    static func localName(_ query: [UInt8]) -> [UInt8]?
    static func systemNameServer() -> String?
    func emitIP(_ proto: UInt8, from source: UInt32, to destination: UInt32? = nil, _ payload: [UInt8])
}

// Internal, reached by tests through @testable import:
struct NetInfoServer {
    static let portMapperPort: UInt16 = 111, bindingPort: UInt16 = 986, netInfoPort: UInt16 = 987
    static let ports: Set<UInt16>                               // [111, 986, 987]
    struct Directory {
        var parent: Int?
        var children: [Int]
        var properties: [(key: String, values: [String])]
    }
    let directories: [Directory]
    init(machine: String, address: UInt32, gatewayName: String, gateway: UInt32, nameServer: UInt32)
    func reply(to call: [UInt8]) -> [UInt8]?
    func replies(in buffer: inout [UInt8]) -> [UInt8]
}
```

`emitIP` must be called on `queue` (tests use `queue.sync`). `checksum` must accept any
`Sequence` (arrays, slices with non-zero start, lazy sequences, single-pass iterators — it
iterates once) and any `UInt32` initial sum, including `UInt32.max`.

## 4. Behaviour

### 4.1 Threads, queue and counters

All guest frames, timers, socket callbacks and `GuestService` calls are handled one at a time
on the network's serial queue.

- `transmit(frame)`: counts one sent frame immediately, then handles the frame on the queue.
- `receive()`: takes the oldest frame waiting for the guest (counting one received), or nil.
  Callable from any thread.
- `counts`: (frames transmitted by the guest, frames taken by `receive`).
- `settle()`: returns once everything already queued has run (frames transmitted before the
  call have been handled). Host sockets may still answer later.
- `addService(port:_:)`: on the queue, before returning, makes `make` the factory for guest
  TCP connections to that port at 10.7.4.1, replacing any earlier one (including the
  built-in NetInfo service on 111/986/987). Each connection calls `make` once.
- `init(nameServer:gatewayHost:)`: the host name server is `nameServer`, else
  `systemNameServer()`, else `"1.1.1.1"`. `gatewayHost` is where connections to 10.7.4.1 go.
  The NetInfo service (4.12) is registered on ports 111, 986 and 987. Nothing starts until the
  first frame arrives.
- `systemNameServer()`: the second word of the first line of `/etc/resolv.conf` (words
  separated by spaces/tabs) whose first word is `nameserver` and that has at least two words;
  nil if none or unreadable.
- `stop()` (on deinit the same, without waiting for it): on the queue, before returning: stop the timer, abandon every TCP
  connection (peers closed, nothing sent to the guest), cancel every UDP flow, close the ICMP
  socket, and ignore all later frames. Frames already queued for the guest stay receivable.

### 4.2 Frames to the guest

Every frame for the guest is: destination MAC (normally the guest's learned MAC, initially
FF:FF:FF:FF:FF:FF), source MAC 02:4D:58:54:00:01, the 2-byte type, the payload, then zero
bytes up to a length of 60 if shorter. It is appended to the guest's queue only if fewer than
512 frames are waiting; otherwise it is silently lost. **[compat]**

**IP packets** to the guest (destination defaults to the current guest address, initially
10.7.4.20): a 16-bit identification counter, starting at 1, is incremented once per packet
(wrapping) and its new value used — so the first packet a fresh network sends carries 2.
Payloads longer than 1,480 bytes are fragmented into pieces of 1,480 (the last smaller); an
empty payload still makes one packet. Each piece has the header `45 00`, total length (20 +
piece), identification, flags/offset = (byte offset / 8) with $2000 set on every piece but the
last, TTL 64, protocol, header checksum, source, destination. **[compat]**

**UDP datagrams** to the guest: source port, destination port, length 8 + payload, checksum
over the pseudo-header (protocol 17) and the datagram; a computed checksum of 0 is sent as
$FFFF.

### 4.3 Frames from the guest

Frames shorter than 14 bytes, or arriving after `stop`, are ignored. Otherwise: if the source
MAC (bytes 6–11) is unicast (low bit of byte 6 clear) it becomes the guest MAC; the first such
frame also sets the alarm (4.11). Type $0806 is ARP, $0800 IPv4, anything else is
ignored. Checksums of guest packets are never verified.

**ARP.** Needs at least 28 bytes with hardware type 1, protocol $0800 and operation 1
(request); others are ignored. Let S be the sender IP (bytes 14–17) and T the target IP (bytes
24–27). Ignored when T = S (gratuitous announcement), T = 0, or T is the current guest address
while S ≠ 0. Otherwise a reply goes to the requester's hardware address (bytes 8–13):
`00 01 08 00 06 04 00 02`, the gateway MAC, T, the requester's MAC, S. So every address but
the guest's is claimed by the gateway — and a probe for the guest's address sent from 0.0.0.0
is answered too. **[compat]**

**IPv4.** Needs at least 20 bytes, version 4, header length ≥ 20, header length ≤ total length
≤ bytes present — anything else is dropped. A packet in pieces is put together (`Reassembly`): eight
at a time, the oldest giving way; pieces that overlap or lie behind the last drop the packet, the same
piece again is ignored. If the source address is inside 10.7.4.0/24 and is neither .2 nor
.3, it becomes the guest address (replies then go to it). The body is the bytes between the
header and the total length; protocol 1 is ICMP, 6 TCP, 17 UDP, others are dropped. "Local"
below means inside 10.7.4.0/24 or exactly 255.255.255.255.

### 4.4 ICMP

Messages shorter than 8 bytes are dropped.

- **Echo request (8) to a local address**: answered with an echo reply — type 0, code 0,
  bytes 4 onward copied, new checksum — from the address that was pinged, or from 10.7.4.1 when
  the ping went to 255.255.255.255 or 10.7.4.255, to the sender. Any local address answers,
  even ones nobody holds. **[compat]**
- **Echo request elsewhere**: on first use an unprivileged ICMP datagram socket is opened (if
  that fails, pings are silently dropped); the message is sent unchanged to the destination.
  Each reply the socket receives (it includes an IP header) is passed on to the guest if it is
  at least 28 bytes, version 4, holds at least header + 8 bytes and is an echo reply (type 0):
  as an ICMP packet from the reply's source address, carrying everything from the ICMP
  header on.
- **Address mask request (17)**, at least 12 bytes, to a local address: reply type 18, code
  0, bytes 4–7 copied, mask 255.255.255.0, new checksum; from 10.7.4.1 to the sender, or to
  255.255.255.255 when the sender is 0.0.0.0.
- Everything else is dropped.

### 4.5 UDP

Datagrams shorter than 8 bytes, or whose length field is below 8 or beyond the bytes present,
are dropped. The payload is the bytes from 8 to the length field. The first matching rule
applies:

| Destination port / address | Handling |
|---|---|
| 67, any address | BOOTP/DHCP (4.6) |
| 520, local | if the payload is ≥ 4 bytes and byte 0 is 1 (request): announce the route to the sender's address and port. Nothing else either way. |
| 123, local | NTP (4.8) |
| 111, 986 or 987, and the address is 10.7.4.1 or ends in .255 (low byte $FF, any network) | NetInfo RPC (4.12); a reply, if any, goes from 10.7.4.1 and the same port to the sender |
| 53 at 10.7.4.53 | a local DNS answer (4.9) from 10.7.4.53:53 to the sender if there is one, else forwarded as below |
| anything else | forwarded (4.10) |

### 4.6 BOOTP and DHCP **[compat]**

Requests shorter than 236 bytes or not starting `01 01 06` are dropped. The 4 bytes at 236
(when present) select the vendor area V of the reply:

- `NeXT`: V = `4E 65 58 54 01` (the NeXT vendor format, version 1, no question to the user).
- `63 82 53 63` (DHCP): the options after 240 are scanned — 0 is padding (no length byte), 255
  ends the scan (bytes after it are ignored), any other option needs a length byte and that
  many bytes inside the request, and option 53 must have length 1. Any violation drops the
  request. The message type is option 53's value (0 if absent). V = the cookie, then
  `35 01 02` (offer) for type 1 (discover) or `35 01 05` (ack) for type 3 (request) and no
  type option for any other type, then `01 04 FF FF FF 00`, `03 04 0A 07 04 01`,
  `06 04 0A 07 04 35`, `0C 04 6E 65 78 74` (`next`), `33 04 00 01 51 80` (one day),
  `36 04 0A 07 04 01`, `FF` (the options in the order of RFC 2132's option numbers).
- anything else (including no cookie): V is empty.

The reply: `02 01 06 00`, the request's bytes 4–7 (xid), eight zero bytes, yiaddr 10.7.4.20,
siaddr 10.7.4.1, giaddr 10.7.4.1, the request's bytes 28–43 (chaddr), sname `mac` padded with
zeros to 64 bytes, the request's bytes 108–235 (file), V, then zeros up to 300 bytes if
shorter. It is sent from 10.7.4.1:67 to 10.7.4.20:68 (always that address, whatever the guest
uses), and the next route announcement is made due immediately.

### 4.7 RIP

A route announcement is a UDP datagram from 10.7.4.1:520 — to 255.255.255.255:520 when made
by the timer, to the asker when answering a request — whose 24-byte payload is
`02 01 00 00` (response, version 1), `00 02 00 00` (family IP), twelve zero bytes (destination
0.0.0.0) and `00 00 00 01` (metric 1): "the gateway is the default route".

### 4.8 NTP

Requests shorter than 48 bytes are dropped. With T the host's current time as seconds since
1900 (Unix time + 2,208,988,800) written as 32-bit seconds (which begin again at 0 in 2036) and 32-bit binary fraction, the
48-byte reply is: byte 0 = (request byte 0 AND $38) OR 4 (same version, server mode, no leap
warning), stratum 1, the request's poll byte, precision $EC, root delay and dispersion 0,
reference id `LOCL`, reference time T, originate time = request bytes 40–47, receive time T,
transmit time T. It is sent from the address asked when that is local and does not end in .255,
else from 10.7.4.1, port 123, to the sender.

### 4.9 Local DNS names **[compat]**

`localName(query)` answers only:
- queries longer than 16 bytes whose byte 2 has the top five bits clear (a standard query; the
  AA/TC/RD bits may be anything) and whose question count is 1;
- a name of labels starting at byte 12, each shorter than 64 and followed by at least one more
  byte, ended by a zero byte, after which type and class must be complete, class 1;
- type 1 (A) for exactly one label equal, case-insensitively, to `next` or `mac` → data
  10.7.4.20 or 10.7.4.1;
- type 12 (PTR) for exactly `<n>.4.7.10.in-addr.arpa` (case-insensitive) where `<n>` parses as
  a decimal integer 0–255 (a leading `+` or zeros are accepted) and 10.7.4.n is one of those
  two addresses → data = that name as one label plus a zero byte.

Anything else returns nil (and is then forwarded). The answer: the query id, `85 80` (response,
authoritative, recursion desired and available, no error), counts 1, 1, 0, 0, the question
exactly as sent (original case), then `C0 0C`, the type, class 1, TTL 3,600, data length and
data.

### 4.10 UDP forwarding

A UDP flow is identified by (guest source port, destination address, destination port). For a
known flow, the payload is sent on its socket and its last-use time refreshed. For a new flow,
the destination maps to a host: 10.7.4.1 → `gatewayHost`; 10.7.4.53 → the host name server; any
other local address → nowhere (dropped); otherwise the same IPv4 address. A UDP socket to that
host and port is opened on the queue, starts listening, and the payload is sent. Each
non-empty datagram it receives while it is still the flow's socket refreshes the last-use time
and goes to the guest from (destination address, destination port) to (current guest address,
guest port) — fragmented if large. Listening stops on an error. Flows unused for 120 s are
cancelled by the timer. **[compat]**

### 4.11 The timer **[compat]**

Set by the first guest frame, it goes off on the queue when something is due (`CLEANROOM_SPEC.md`
3.11; as first written it ran every 50 ms): if a route announcement is
due (initially it is, so the first frame brings one), send one to 255.255.255.255:520 and make
the next due in 30 s; give every TCP connection whose retransmission deadline has passed its
timeout (4.13); drop UDP flows idle for more than 120 s.

### 4.12 NetInfo and Sun RPC **[compat]**

**Domain.** `NetInfoServer(machine: m, address: a, gatewayName: g, gateway: G, nameServer: N)`
holds eight directories; the ID is the index, every instance number is 1, and `children` lists
the IDs whose parent is this one, ascending.

| ID | Parent | Properties in order (key: values) |
|---|---|---|
| 0 | — | `master`: [`g/network`]; `trusted_networks`: [first three octets of a, dotted] |
| 1 | 0 | `name`: [`locations`] |
| 2 | 1 | `name`: [`ntp`]; `server`: [g]; `host`: [g] |
| 3 | 1 | `name`: [`resolver`]; `nameserver`: [N dotted] |
| 4 | 0 | `name`: [`machines`] |
| 5 | 4 | `name`: [m]; `ip_address`: [a dotted]; `serves`: [`m/local`] |
| 6 | 4 | `name`: [g]; `ip_address`: [G dotted]; `serves`: [`./network`] |
| 7 | 0 | `name`: [`mounts`] |

After `announce(printer)` (`NetworkPrinter`: name, note, type, queue; added 23 December 2026) there are
two more: 8, in 0, `name`: [`printers`]; and 9, in 8, with `name`, `note`, `ty` (type), `lp`: [empty],
`rm`: [gateway name], `rp`: [queue], `sd`: [`/usr/spool/NeXT/` + name] and `mx`: [`0`], the names of
printcap(5). NeXTSTEP looks for `/printers` in this domain as in its own, makes the spool folder and
offers the printer in its print panel.

Where this layout comes from: CLEANROOM_SPEC.md, "NetInfo domain: evidence".

The network uses m = `next`, a = 10.7.4.20, g = `mac`, G = 10.7.4.1, N = 10.7.4.53.

**XDR.** Every item is a multiple of 4 bytes, big-endian. A *long* is 4 bytes. *Opaque* data /
a *string* (UTF-8) is a long byte count, the bytes, and zero padding to a multiple of 4. When
reading, a count above 4,096 or beyond the bytes present fails; missing padding at the very end
is tolerated. A *list* is a long count followed by that many strings. A *property list* is a
long count followed by, for each property, its key string and its value list. An *object id*
is two longs: ID, instance 1.

**`reply(to:)`** parses: xid, message type (must be 0 = call), RPC version (must be 2), program,
version (ignored), procedure, credential flavour and opaque body, verifier flavour and opaque
body (flavours ignored). Any failure → nil (no reply). The reply begins xid, 1 (reply),
0 (accepted), 0, 0 (null verifier), followed by an accept status and a result:

| Call | Result |
|---|---|
| program unknown (not 100000, 100026, 200100000, 200100001) | status 1 (program unavailable) |
| port mapper 100000, procedure 0; binder 200100001, 0; NetInfo 200100000, 0 | status 0, empty |
| port mapper 3 (GETPORT), argument program P | status 0, long port(P); a missing argument gives status 4 (garbage) |
| port mapper 5 (CALLIT), arguments program, version, procedure, opaque arguments | the inner call is performed; only a successful inner result is answered — status 0, long port(program), the inner result as opaque. A failed parse or any other inner outcome → nil (a broadcast must not be answered by a non-server) |
| bootparams 100026, 1 (WHOAMI) | status 0: string m, string "" (domain), long 1 (address type), then the four octets of G each as a long |
| binder 3 (GETREGISTER), string tag | `network` → status 0, longs 0, 987, 987; other → status 0, long 19; missing tag → status 4 |
| binder 4 (LISTREG) | status 0: longs 0, 1, string `network`, longs 987, 987, 0 |
| binder 8 (BIND), arguments long, string, string tag | `network` → status 0, long 0; another tag → status 1; missing → status 4 |
| NetInfo, procedures below | |
| any other procedure of a known program | status 3 (procedure unavailable) |

port(P): 111 for the port mapper and bootparams, 986 for the binder, 0 for anything else —
including NetInfo itself, which is found through the binder.

NetInfo procedures (status 0 = success, then "nst" = NetInfo status long):

| Procedure | Result |
|---|---|
| 1 STATISTICS | property list [(`checksum`, [decimal of Σ(ID + 1) = "36"])] — no NetInfo status in front |
| 2 ROOT | nst 0, object id 0 |
| 22 RPARENT | nst 11 (this is the network root) |
| every other procedure | first reads an object id (two longs; missing → status 4 garbage); ID ≥ 9 → nst 1 (bad id); then: |
| 3 SELF | nst 0, object id |
| 4 PARENT | no parent → nst 11; else nst 0, long parent, object id (of the asked directory) |
| 7 READ | nst 0, object id, property list |
| 9 CHILDREN | nst 0, long count, the child IDs, object id |
| 10 LOOKUP key value | children having `value` among their `key` values; none → nst 5; else nst 0, count, IDs, object id; missing strings → status 4 |
| 11 LIST key | nst 0, child count, then per child: its ID and either long 1 + its value list for `key`, or long 0; object id |
| 14 READPROP index | index ≥ property count → nst 6; else nst 0, value list, object id |
| 17 LISTPROPS | nst 0, list of keys, object id |
| 28 LOOKUPREAD key value | first matching child → nst 0, its object id, its property list; none → nst 5 |
| anything else (all writes) | status 3 — but only after the object id was read and found valid |

**Record marking (TCP).** `replies(in: &buffer)`: while at least 4 bytes remain, read a mark;
if its top bit (last fragment) is clear or its length (low 31 bits) exceeds 65,536, the whole
rest of the buffer is discarded and reading stops; if the record is not complete yet, stop and
keep it; else answer the record (when `reply` gives a reply, output a mark of
$80000000 | reply length, then the reply) and continue. Consumed bytes are removed from the
buffer; the replies of all complete records are returned concatenated.

**NetInfo over TCP.** The built-in service on 111/986/987 appends what it receives to its
buffer, answers every complete record, and sends the replies (if any) in one piece. It never
closes the connection itself; after `closed()` it sends nothing.

### 4.13 TCP

The gateway terminates every guest TCP connection. A connection is identified by (guest port,
destination address, destination port) — the guest's own address is not part of it. Segments
to the guest have the connection's destination as their source; window scaling, SACK,
timestamps and urgent data are not used. Sequence comparisons are modulo 2³².

**Segments arriving without a connection.** Segments shorter than 20 bytes or with a data
offset below 20 or beyond the segment are dropped. If a connection exists, the segment goes to
it — unless it is a SYN without ACK while the connection is established or closed, in which case
that connection is closed silently and the SYN is treated as new. RST segments without a
connection are ignored. A SYN without ACK opens a connection if a peer can be found:
- destination 10.7.4.1 with a registered service for the port → that service (a fresh object);
- otherwise the destination's host (as in 4.10; local addresses other than .2/.3 have none) →
  a host TCP connection with no-delay and a 30 s connect timeout.
Without a peer, or for any other segment, a reset is sent: with ACK set, RST with sequence =
the segment's acknowledgement number and acknowledgement 0; without ACK, RST|ACK with sequence
0 and acknowledgement = sequence + payload length + 1 if SYN or FIN was set. Window 0.

The guest's maximum segment size comes from the MSS option (kind 2, when its four bytes are
present) in the SYN's options — kind 0 ends the scan, kind 1 is one byte, others are skipped by
their length (at least 2); default 536; clamped to 64…1460.

**Opening.** The connection starts *connecting*: the peer is opened and nothing is sent to the
guest yet. A service peer is ready at once (on the next turn of the queue); a host connection
is ready when the host connects and fails if it fails or is refused (Network.framework's
"waiting" counts as refused). On ready: state *opening*, send SYN|ACK with a random initial
sequence ISS, acknowledgement = guest's sequence + 1, MSS option `02 04 05 B4`, and arm the
retransmission timer. On failure before the connection is established, or while established
before the guest has sent FIN: RST|ACK (sequence 0 while connecting, else next to send;
acknowledgement = next expected) and the connection is gone. A peer failure after the guest's
FIN merely ends the peer's stream (the gateway's FIN follows); one after the peer already
ended is ignored. While opening, a repeated SYN resends the SYN|ACK; an ACK of exactly ISS + 1
makes the connection *established*, and the rest of that same segment (payload, FIN) is then
handled as for an established connection; other segments are ignored.

**Window offered to the guest**: 65,535 minus the bytes written to the peer but not yet
confirmed (a final "end" write counts as 1), never below 0. Every segment sent carries it and
acknowledgement = next expected guest byte.

**Guest → peer.** Established only. A segment whose sequence is exactly the next expected:
its payload (unless the guest already sent FIN) is written to the peer and the expected
sequence advances; a FIN (the first one) marks the guest finished, advances by 1 and writes an
end-of-stream to the peer; if the segment had payload or FIN, an ACK is sent. A segment with
any other sequence and payload or FIN is dropped and answered with an ACK (no reassembly of
out-of-order data). When a write completes: if it failed (and the peer had not finished
sending) the connection is reset; if the offered window had been advertised below the MSS and
is now at least the MSS, an ACK announces the opening (window update).

**Peer → guest.** The connection buffers up to 128 KiB of peer data not yet acknowledged by
the guest, asking the peer for more whenever the buffer is below that and the peer has not
finished. Data is sent as soon as the guest's window allows, in segments of at most the MSS,
`ACK` with `PSH` added on the segment that reaches the end of the buffer. When everything is
sent and the peer has finished, a FIN|ACK follows (counting one sequence number). A peer read
that fails before the guest finished resets the connection; an end or a failure otherwise
marks the peer finished.

**Acknowledgements from the guest.** An ACK that advances past the oldest unacknowledged byte
without going beyond the highest byte ever sent releases that much from the buffer (if the
peer finished and the ACK covers the whole buffer plus one, the FIN is acknowledged too),
resets the retransmission count and interval and the duplicate count, clears the timer, and —
when the buffer is now empty and the peer is still sending — tells the peer `drained`. An ACK
that does not advance, on a segment without payload or FIN, while data is outstanding and the
window is unchanged, is a duplicate; on the third, everything outstanding is retransmitted
(fast retransmit). The guest's window is then recorded and sending continues.

**Retransmission.** The timer is armed whenever data or FIN is outstanding, or data waits on a
zero window; it is cleared when nothing is outstanding. The interval starts at 0.5 s and
doubles on every timeout up to 8 s; it returns to 0.5 s when new data is acknowledged. On
timeout: more than 40 timeouts in a row reset the connection; while opening, the SYN|ACK is
sent again; otherwise sending restarts from the oldest unacknowledged byte (an unacknowledged
FIN is sent again after the data), and at least one byte is sent even into a zero window
(window probe). **[compat]**

**Closing.** When the guest has finished, the gateway's FIN is acknowledged and every write to
the peer is confirmed, the connection closes quietly. A RST from the guest closes it without a
reply. A reset by the gateway sends RST|ACK (sequence = next to send, or 0 while connecting;
acknowledgement = next expected; window 0). In every case the peer is closed and the
connection forgotten; later segments for it get the stateless reset above.

**Service peers.** A `GuestService` is given `send` and `close` callables usable from any
thread (they hop onto the queue; after the connection is gone they do nothing). Bytes sent are
delivered to the guest in order; `close` makes the gateway send FIN after them. The service's
`received` gets each non-empty in-order guest payload, `drained` is called whenever an ACK
from the guest advances and leaves nothing buffered unacknowledged (not after the bare
handshake, and not once the service has called `close`), and `closed` exactly once — when the
guest sends FIN or the connection ends any other way. Bytes the service hands over after
that are dropped; bytes it handed over before are still sent, followed by the gateway's FIN.
For a service that greets on `opened`, answers each message and finally replies and calls
`close`, the calls it sees are: `drained`, `received`, `drained`, `received`, `closed`.

### 4.14 Ports of the Mac that lead to the guest

Added 22 December 2026. **[compat]** throughout, except what FTP is (RFC 959).

`ForwardedPort` is a pair written `mac:guest` in decimal, both 1 to 65535 (`8023:23`), and
`ForwardedPort.list(_:)` any number of them separated by commas or white space; it is nil if one
cannot be read or a port of the Mac's comes twice. `help` says so in words.

`forward(port)` listens on the Mac's TCP port `port.mac`, on 127.0.0.1 only, so that nobody
else on the Mac's network can reach the guest; it returns when that is so, or throws
`ForwardedPort.Unavailable`, whose description names the port and the system's reason. The port
is given back by `stop()`, which waits for the system to close it (a second at most); it can be
had again at once, also just after a session.

**A connection to the port** is accepted, and the gateway then calls the guest: a connection of
4.13 whose far end is 10.7.4.1 and a port of the gateway's own, from 49152 to 65535, the next one
each time, not one in use. It goes through *connecting* as in 4.13 and then, in place of
*opening*, *calling*: SYN with a random sequence ISS, acknowledgement 0, MSS option 1460. The SYN
is sent again as in 4.13; after 7 without an answer (half a minute) the connection is reset. A
SYN|ACK that acknowledges exactly ISS + 1 makes it *established*; the window, the sequence and
the MSS option (536 without one) are the guest's; it is acknowledged at once and data follows. A
RST ends it, and the program on the Mac sees its connection end. Other segments are ignored. A
SYN|ACK repeated later is acknowledged again. From there all is as in 4.13. What the program
sent before the guest answered is kept for it. The guest need not have sent any frame before;
frames then go to FF:FF:FF:FF:FF:FF and 10.7.4.20.

**FTP** (guest port 21). For each file or listing the guest's server opens a port and names it in
its answer to PASV: a line beginning `227 ` whose last run of digits and commas is six numbers,
address and port. The Mac cannot reach that address. If it is the guest's, the gateway opens a
free port of the Mac's own for it, on 127.0.0.1, for one connection within a minute, and the line
becomes `227 Entering Passive Mode (127,0,0,1,p1,p2)` with that port; if it cannot, `425 Can't
open passive connection`. All else passes unchanged and in order. The last bytes of what the
guest sent are held back only while they may be the beginning of such a line (under 512 bytes);
at the end of the stream they are sent. EPSV is not looked at: NeXT's server does not know it.

### 4.15 Programs of the application's (`RemoteProgram`)

RFC 1057 over UDP. A program has a number, a version, a port of the gateway's and a queue on which its
calls are answered, so a slow answer holds nothing else up. The port mapper gives its port for UDP and
0 for anything else, and passes indirect calls on, silent unless they succeed. Another version is
answered with accept status 2 and the one there is. A call that comes again (the same bytes from the same
port) while the first is under way is dropped; if it changed something, the first answer, kept for
the last 64, is sent again and nothing is done twice. `announce(folder:)` puts `mac:PATH` into the
NetInfo directory /mounts with dir /Net, type nfs and options rw, net, intr (autonfsmount(8)).

## 5. How MacXT uses it

- `--forward-port` and Machine > Forwarded Ports… give the list; the session forwards each port
  at Start and says so if it cannot. In a windowless run the option brings the private network
  with it, and the guest then goes no faster than its own time.

- `EmulatorSession` creates one `UserNetwork()` per running machine with networking enabled,
  attaches it to the Ethernet controller as its `NetworkAttachment`, and registers services:
  the guest web browser (`WebBrowserProtocol.port`, GuestBrowserHost), `SystemInfoService` and
  `SystemInfoClipboardService` (MacXTCore, implementing `GuestService`), and the two print
  services (PostScriptPrinting). GuestBrowserHost and PostScriptPrinting import this module for
  `GuestService`.
- `Windowless`/boot tests (`ZZFloppyAppBootTests`, `PVRootBootTests`, `ZZDiskBootTests`)
  create `UserNetwork()` for headless boots.
- App tests with `@testable import UserModeNetwork`: `Tests/MacXTTests/NetworkTests.swift`
  uses the internal constants, `checksum`, and the public interface end to end (ARP, queue
  capacity across refills, BOOTP/DHCP option bytes, malformed DHCP, echo/mask/NTP, DNS local
  and forwarded via a loopback server, TCP to a loopback server with ordering, windowing and
  retransmission timing, service ports and the order of `drained`/`received`/`closed` calls,
  bulk service data with partial acknowledgement and fast retransmit, NetInfo over UDP and
  TCP, refusal, UDP both ways with fragmentation); `Tests/MacXTTests/NetInfoTests.swift` uses
  `NetInfoServer` exactly as the package tests do.

## 6. Test vectors

**Changed 19 December 2026.** The network plan is now 10.7.4.0/24 (gateway .1, name server .53, guest .20, gateway MAC 02:4D:58:54:00:01). Every address and every byte string below was regenerated from the running code with this plan (checksums included).

All verified against the build of 19 December 2026, each with a fresh `UserNetwork(nameServer:
"127.0.0.1")`, the guest MAC 02:00:00:00:00:01 and the frame as the first one transmitted, so
the reply carries IP identification 0002 (the timer's first RIP announcement, id 0003, may
follow and is not shown). Frames are hex; `…` = zero padding to 60 bytes.

1. ARP request (broadcast) from 10.7.4.20 for 10.7.4.1 →
   `02 00 00 00 00 01 02 4D 58 54 00 01 08 06 00 01 08 00 06 04 00 02 02 4D 58 54 00 01 0A 07 04 01 02 00 00 00 00 01 0A 07 04 14 …`
2. ARP request from 10.7.4.20 for 10.7.4.20 → nothing.
3. ICMP echo `08 00 <ck> 12 34 00 01 61 62 63 64` to 10.7.4.1 →
   `02 00 00 00 00 01 02 4D 58 54 00 01 08 00 45 00 00 20 00 02 00 00 40 01 5E B9 0A 07 04 01 0A 07 04 14 00 00 29 04 12 34 00 01 61 62 63 64 …`.
   The same echo sent to 10.7.4.255 gives the identical frame (answered from 10.7.4.1). With
   flags/offset $2000 it is dropped; with $4000 (DF) it is answered identically.
4. ICMP mask request `11 00 <ck> 00 07 00 09 00 00 00 00` from 0.0.0.0 to 255.255.255.255 →
   `… 08 00 45 00 00 20 00 02 00 00 40 01 6C D4 0A 07 04 01 FF FF FF FF 12 00 EE EE 00 07 00 09 FF FF FF 00 …`
5. DNS query id ABCD flags 0100 for `NeXT` A IN, to 10.7.4.53:53 from port 1030 →
   `… 45 00 00 42 00 02 00 00 40 11 5E 53 0A 07 04 35 0A 07 04 14 00 35 04 06 00 2E 13 CA AB CD 85 80 00 01 00 01 00 00 00 00 04 4E 65 58 54 00 00 01 00 01 C0 0C 00 01 00 01 00 00 0E 10 00 04 0A 07 04 14`
6. `localName` of PTR `1.4.7.10.in-addr.arpa` →
   `AB CD 85 80 00 01 00 01 00 00 00 00 01 31 01 34 01 37 02 31 30 07 69 6E 2D 61 64 64 72 04 61 72 70 61 00 00 0C 00 01 C0 0C 00 0C 00 01 00 00 0E 10 00 05 03 6D 61 63 00`;
   PTR `20.4.7.10…` → name `04 6E 65 78 74 00`; PTR `+1.4.7.10…` → answered as for `1`;
   A `next.local`, AAAA `mac`, and A `mac` with flags $8100 → nil.
7. BOOTP (300 bytes: `01 01 06 00 DE AD BE EF`, chaddr 02:00:00:00:00:01, file `mach`, vendor
   `NeXT 01`) from 0.0.0.0:68 to 255.255.255.255:67 → one 342-byte frame to 10.7.4.20:68,
   UDP checksum C62C, payload `02 01 06 00 DE AD BE EF` + 8 zeros + `0A 07 04 14 0A 07 04 01 0A 07 04 01`
   + chaddr (16 bytes) + `6D 61 63` + 61 zeros + `6D 61 63 68` + 124 zeros + `4E 65 58 54 01`
   + zeros to 300.
8. DHCP request (240 bytes, xid 01020304, cookie, options `35 01 03 FF`) → vendor area
   `63 82 53 63 35 01 05 01 04 FF FF FF 00 03 04 0A 07 04 01 06 04 0A 07 04 35 0C 04 6E 65 78 74 33 04 00 01 51 80 36 04 0A 07 04 01 FF`,
   reply 300 bytes, UDP checksum 54B7. A DHCP type 8 (inform) is answered with the same
   options but no `35` option.
9. RIP request (`01 01 00 00` + 20 zeros) from 10.7.4.20:520 to 10.7.4.255:520 →
   `… 45 00 00 34 00 02 00 00 40 11 5E 95 0A 07 04 01 0A 07 04 14 02 08 02 08 00 20 DD 77 02 01 00 00 00 02 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 01`.
10. RPC GETPORT (xid 1234, program 100000 v2 proc 3, null auth, args 200100001, 1, 17, 0) to
    10.7.4.1:111 from port 700 →
    `… 45 00 00 38 00 02 00 00 40 11 5E 91 0A 07 04 01 0A 07 04 14 00 6F 02 BC 00 24 CA 49 00 00 12 34 00 00 00 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03 DA`
11. TCP SYN (seq 1000) from 10.7.4.20:1028 to 10.7.4.77:80 →
    `… 08 00 45 00 00 28 00 02 00 00 40 06 5E 60 0A 07 04 4D 0A 07 04 14 00 50 04 04 00 00 00 00 00 00 03 E9 50 14 00 00 8B 25 …`
12. TCP ACK (seq 1000, ack 55667788) to the same → RST `00 50 04 04 55 66 77 88 00 00 00 00 50 04 00 00 C2 2F 00 00`;
    FIN with 3 payload bytes, no ACK → RST|ACK with acknowledgement `00 00 03 EC`; a RST → nothing.
13. TCP SYN (seq 01020304, MSS 512) to 10.7.4.1:7000 with a registered service → after the peer
    is ready, one 60-byte frame: source port 1B58, destination 0410, acknowledgement
    `01 02 03 05`, data offset/flags `60 12`, window `FF FF`, urgent 0, options `02 04 05 B4`
    (sequence number random).
14. `emitIP(17, from: gateway, 1481 × AB)` on a fresh network (guest MAC unknown) → two frames:
    1,514 bytes with header `FF FF FF FF FF FF 02 4D 58 54 00 01 08 00 45 00 05 DC 00 02 20 00 40 11 38 ED 0A 07 04 01 0A 07 04 14`,
    and 60 bytes with `… 45 00 00 15 00 02 00 B9 40 11 5D FB 0A 07 04 01 0A 07 04 14`.
15. `checksum`: `00 01 F2 03 F4 F5 F6 F7` → 220D; empty → FFFF; `FF` → 00FF; `12 34` with
    initial $10000 → EDCA. `pseudoSum(10.7.4.1, 10.7.4.20, 6, 20)` → 7229 ($1C3D).
16. `NetInfoServer` (next/10.7.4.20/mac/10.7.4.1/10.7.4.53), calls with xid 7, null auth:
    - WHOAMI → `00 00 00 07 00 00 00 01` + 16 zeros + `00 00 00 04 6E 65 78 74 00 00 00 00 00 00 00 01 00 00 00 0A 00 00 00 07 00 00 00 04 00 00 00 01`
    - GETPORT 200100000 → status 0, port `00 00 00 00`
    - CALLIT (100000, 2, 3, args = 200100001) → status 0, `00 00 00 6F 00 00 00 04 00 00 03 DA`
    - LISTREG → status 0, `00 00 00 00 00 00 00 01 00 00 00 07 6E 65 74 77 6F 72 6B 00 00 00 03 DB 00 00 03 DB 00 00 00 00`
    - STATISTICS → status 0, `00 00 00 01 00 00 00 08 63 68 65 63 6B 73 75 6D 00 00 00 01 00 00 00 02 33 36 00 00`
    - NetInfo procedure 99 with id 50 → status 0, nst `00 00 00 01`; with id 0 → status 3; with no
      arguments → status 4. Bootparams procedure 2 → status 3. Message type 1 → nil.
17. `replies(in:)` with a marked ROOT call followed by mark `00 00 00 10` and two bytes → returns
    `80 00 00 24` + the ROOT reply (ending `00 00 00 00 00 00 00 00 00 00 00 01`), buffer empty.

## 7. Not modelled

IP options; protocols other than ICMP echo/mask, UDP
and TCP; connections initiated from outside towards the guest other than through a forwarded
port (4.14), and UDP that way; FTP's active mode through one; TCP urgent data, window
scaling, SACK, timestamps and keep-alive; reordering buffers; IPv6; NetInfo writes or any
domain beyond the directories of 4.12; DHCP lease state (every request gets the same
answer); ICMP errors to the guest for unreachable destinations.
