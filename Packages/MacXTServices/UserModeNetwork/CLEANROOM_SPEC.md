# UserModeNetwork — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTServices/UserModeNetwork/` (library product `UserModeNetwork`):
an unprivileged user-space "NAT" network attached to the emulated Ethernet controller. It
answers ARP, ICMP, BOOTP/DHCP, RIP, NTP, local DNS names and NetInfo itself, and carries the
guest's TCP connections and UDP datagrams over ordinary host sockets (Network.framework),
plus in-process services on gateway TCP ports.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
08dac6f) and the `NetworkAttachment` protocol of MB8795Ethernet. Protocol references named by
the source: BOOTP RFC 951/1497, DHCP option encoding RFC 2132, ICMP mask reply RFC 950, RIP
RFC 1058, NTP RFC 1305, Sun RPC/XDR RFC 1057/1014. Addresses, names, timers and the NetInfo
domain contents are guest-compatibility policy and marked **[compat]**.

Notation: all wire fields are big-endian. "Local" address = in 10.7.4.0/24 or
255.255.255.255. "Emit X" = queue a frame for the guest (3.2). Checksums of guest packets are
never verified.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `UserModeNetwork` and test target `UserModeNetworkTests` of `Packages/MacXTServices/Package.swift` (tools 6.0, macOS 14+). Depends on `MB8795Ethernet` (package `MacXTChips`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/UserModeNetwork/UserNetwork.swift` | 64 | `UserNetwork`: the handle the machine and the application hold; the network's plan. |
| `Sources/UserModeNetwork/Gateway.swift` | 242 | Internal `Gateway`: frames from and to the guest, ARP, IP, the alarm (3.11). |
| `Sources/UserModeNetwork/GatewayICMP.swift` | 70 | ICMP answers; `EchoSocket`, pings through the Mac. |
| `Sources/UserModeNetwork/GatewayUDP.swift` | 93 | UDP dispatch and forwarding. |
| `Sources/UserModeNetwork/GatewayServices.swift` | 126 | BOOTP/DHCP, RIP, NTP, local DNS names. |
| `Sources/UserModeNetwork/WireFormat.swift` | 105 | `Fields` (reading a packet), `FrameWriter` (writing one where it stays), the checksum. |
| `Sources/UserModeNetwork/UserTCP.swift` | 146 | The table of TCP connections; segment headers; segments nobody takes. |
| `Sources/UserModeNetwork/TCPFlow.swift` | 253 | `Flow`: one guest connection. |
| `Sources/UserModeNetwork/ForwardedPorts.swift` | 182 | `ForwardedPort`, the Mac's ports that lead to the guest, `FTPPeer`. `CLEANROOM_II.md`, 4.14. |
| `Sources/UserModeNetwork/Outbox.swift` | 83 | `Outbox`: what a connection has for the guest, sent and acknowledged. |
| `Sources/UserModeNetwork/StreamPeer.swift` | 131 | Host-socket and in-process peers. |
| `Sources/UserModeNetwork/GuestService.swift` | 18 | `GuestService`. |
| `Sources/UserModeNetwork/XDR.swift` | 73 | XDR for the NetInfo server. |
| `Sources/UserModeNetwork/NetInfo.swift` | 263 | Internal `NetInfoServer`: fixed read-only NetInfo "network" domain over Sun RPC (port mapper, bootparams WHOAMI, NetInfo binder, NetInfo reads), UDP and TCP record marking. |
| `Tests/UserModeNetworkTests/NetworkTests.swift` | 24 | ARP through the public frame interface. |
| `Tests/UserModeNetworkTests/OutboxTests.swift` | 57 | `outboxIsAStreamWithAPlaceInIt`: the outbox against a plain model of a stream. |
| `Tests/UserModeNetworkTests/GatewayLifeTests.swift` | 52 | Letting go of the network at any moment (3.12), the clock after 2036 (3.9), when the route is announced (3.11). |
| `Tests/UserModeNetworkTests/NetInfoTests.swift` | 159 | RPC/NetInfo exchanges byte for byte. |
| `Tests/UserModeNetworkTests/ChecksumTests.swift` | 41 | Internet checksum against an RFC 1071 reference; opt-in benchmark. |

From MB8795Ethernet: `public protocol NetworkAttachment: AnyObject, Sendable` with
`transmit(_ frame: [UInt8])` (guest → network) and `receive() -> [UInt8]?` (next frame for
the guest, or nil).

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public protocol GuestService: AnyObject`
- `func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)`
  — connection open; `send` queues bytes for the guest, `close` ends the connection after
  they are delivered; both callable from any thread.
- `func received(_ data: Data)` — guest bytes, in order.
- `func drained()` — the guest has acknowledged everything sent so far.
- `func closed()` — the guest closed the connection, or it is gone.
All four are called on the network's serial queue.

### 2.2 `public final class UserNetwork: NetworkAttachment, @unchecked Sendable`

| Member | Behaviour |
|---|---|
| `public init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1")` | Host name server := argument ?? first "nameserver" in /etc/resolv.conf ?? "1.1.1.1". Registers the NetInfo TCP service (3.10) on ports 111, 986, 987. |
| `public func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService)` | Synchronously on the queue, maps gateway TCP port → factory (replacing any). Each guest connection gets a new service. |
| `public var counts: (sent: Int, received: Int)` | Frames transmitted by / delivered to the guest. |
| `public func transmit(_ frame: [UInt8])` | sent += 1; process the frame asynchronously on the queue (3.3). |
| `public func receive() -> [UInt8]?` | Pop the oldest queued frame (received += 1) or nil. |
| `public func settle()` | Returns once all earlier transmitted frames were processed (a synchronous empty task on the queue). Host-socket replies may still be outstanding. |
| `public func stop()` | 3.12. Also called on deinit. |

Internal constants: network 10.7.4.0, mask 255.255.255.0, gateway 10.7.4.1, name server
10.7.4.53, guest 10.7.4.20, broadcast 10.7.4.255, gateway MAC 02:4D:58:54:00:01, guest name
"next", gateway name "mac". **[compat]**

`systemNameServer()`: read /etc/resolv.conf as UTF-8; for each line split on spaces/tabs, the
first line with ≥ 2 words whose first word is "nameserver" gives word 2.

---

## Part 3 — Detailed behaviour: UserNetwork

State (queue-only unless noted): guest MAC (initially FF×6), guest address (initially
10.7.4.20), IP identification (initially 1), TCP layer, UDP flow table, service table, NetInfo
server, timer, route-announcement due time (initially "now"), ICMP echo socket, stopped flag.
Lock-protected: inbound frame queue, sent/received counts.

### 3.1 Helpers
- Internet checksum: sum big-endian 16-bit words (odd trailing byte as high byte) onto an
  initial sum, fold carries, one's complement.
- Pseudo-header sum: source hi + lo + destination hi + lo + protocol + length.
- Performance: for arrays and slices the checksum reads whole 16-bit words from memory into a
  64-bit sum and folds the carries once at the end (same result: one's-complement addition is
  order-free); the pseudo-header sum adds its six terms directly, building no array.

### 3.2 Emitting
- Frame: destination MAC (given, else guest MAC) + gateway MAC + 2-byte type + payload, zero
  padded to 60 bytes. Appended to the inbound queue only if it holds fewer than 512 frames;
  otherwise silently dropped. **[compat]**
- emitIP(proto, source, destination = guest address, payload): identification += 1 (once per
  packet). Split payload into pieces of ≤ 1,480 bytes (at least one piece, even if empty). Each
  piece: header 45 00, total length 20 + n, identification, flags/offset = (offset / 8) | $2000
  if more pieces follow, TTL 64, protocol, header checksum, source, destination; type $0800.
- emitUDP(source addr:port, destination addr:port, payload): header source port, destination
  port, length 8 + n, checksum over pseudo-header (protocol 17) + datagram; a computed 0 is
  sent as $FFFF. Then emitIP protocol 17.

### 3.3 Frame input
Ignore if stopped or shorter than 14 bytes. If the source MAC (bytes 6–11) is unicast (byte 6
bit 0 clear) it becomes the guest MAC. Start the timer (3.11) if not running. Type $0806 → ARP,
$0800 → IP, else ignore.

### 3.4 ARP
Require ≥ 28 bytes, hardware type 1, protocol $0800, operation 1. sender IP = bytes 14–17,
target IP = 24–27. Ignore if target = sender, target = 0, or target = guest address while
sender ≠ 0. Otherwise reply (to the requester's MAC, bytes 8–13): 0001 0800 06 04 0002, gateway
MAC, target IP, requester MAC, sender IP. Every other address is answered with the gateway MAC.

### 3.5 IP
Require ≥ 20 bytes, version 4, IHL × 4 ≥ 20, header length ≤ total length ≤ available bytes.
Drop if flags/offset AND $3FFF ≠ 0 (any fragment; DF alone is fine). If the source is in
10.7.4.0/24 and is neither gateway nor name server, it becomes the guest address. Body =
bytes from IHL to total length. Protocol 1 → ICMP, 6 → TCP (Part 4), 17 → UDP, else drop.

### 3.6 ICMP (message ≥ 8 bytes)
- Type 8 to a local destination: reply type 0 code 0, bytes 4… copied, checksum; source =
  gateway if destination is 255.255.255.255 or 10.7.4.255, else the destination; to the
  sender. (Any local address answers.)
- Type 8 elsewhere: lazily open an unprivileged ICMP datagram socket (AF_INET, SOCK_DGRAM,
  IPPROTO_ICMP) with a read source on the queue; send the whole message to the destination.
  Each received reply (includes IP header): require ≥ 28 bytes, version 4, ≥ header + 8 bytes,
  ICMP type 0; emitIP protocol 1 from the reply's source address (header bytes 12–15) to the
  guest, payload from the ICMP header on. Socket failure: drop silently.
- Type 17 (mask request), ≥ 12 bytes, local destination: reply type 18, code 0, bytes 4–7
  copied, mask 255.255.255.0, checksum; from gateway to the sender (255.255.255.255 if 0).
- Others: drop.

### 3.7 UDP input
Require ≥ 8 bytes, 8 ≤ length field ≤ available. Payload = bytes 8..<length. Dispatch on the
destination port, first match wins:
1. 67 (any destination): BOOTP (3.8).
2. 520, local destination: if payload ≥ 4 bytes and byte 0 = 1 (request), announce the route
   (3.9) to sender address:port. Stop either way.
3. 123, local destination: NTP (3.9). Stop.
4. 111, 986 or 987 with destination = gateway or low byte $FF: NetInfo reply (Part 5); if any,
   emitUDP from gateway:port to sender. Stop either way.
5. 53 to the name server: if a local answer exists (3.9), emitUDP from name server:53 to
   sender and stop; else fall through.
6. Forward: key = (guest source port, destination address, destination port). Existing flow:
   update last-used and send the payload. New: map the destination to a host (gateway →
   gatewayHost; name server → host name server; any other local address → drop; else that
   IPv4 address); open a UDP connection on the queue, start receiving, send the payload.
   Each received non-empty message (while the flow is still the table's entry) updates
   last-used and is emitted from (destination address, destination port) to (guest address,
   guest port); receiving continues until an error.

### 3.8 BOOTP / DHCP
Require ≥ 236 bytes starting 01 01 06. cookie = bytes 236–239.
- "NeXT": vendor = "NeXT" + $01 (version 1, no interactive question).
- 99.130.83.99 (DHCP): parse options from 240: 0 = pad, 255 = end; length overrunning → drop
  the request; option 53 must have length 1 (else drop) and gives the message type. vendor =
  cookie; type 1 (DISCOVER) → 53,1,2 (OFFER); type 3 (REQUEST) → 53,1,5 (ACK); other types add
  no 53. Then 54 (server id) gateway, 1 mask, 3 router gateway, 6 DNS name server, 51 lease
  86,400 s, 12 host name "next" (each tag, length, value), then 255.
- Other cookie: vendor empty.
Reply length max(300, 236 + vendor): 02 01 06, hops 0, xid (4–7) copied, secs/flags/ciaddr
zero, yiaddr 10.7.4.20, siaddr gateway, giaddr gateway, chaddr (28–43) copied, sname "mac"
(zero padded), file (108–235) copied, vendor at 236. emitUDP gateway:67 → 10.7.4.20:68. Then
route announcement due := now. **[compat]**

### 3.9 RIP, NTP, local DNS
- Route announcement: emitUDP gateway:520 → (default 255.255.255.255:520) with 24 bytes:
  02 01 00 00 (response, version 1), 00 02 00 00, 12 zero bytes (address 0.0.0.0), 00 00 00 01
  (metric 1).
- NTP (request ≥ 48): now = Unix time + 2,208,988,800, modulo 2^32 (from
  February 2036 it begins again at 0); stamp = UInt32 seconds + UInt32
  (fraction × 2^32). Reply 48 bytes: byte 0 = (request byte 0 AND $38) | 4; stratum 1; poll
  copied; precision $EC; root delay/dispersion 0; reference id "LOCL"; reference = stamp;
  originate = request bytes 40–47; receive = transmit = stamp. Source = destination if local
  and low byte ≠ $FF, else gateway; port 123; to sender.
- Local DNS answer: require > 16 bytes, (byte 2 AND $F8) = 0, QDCOUNT = 1. Labels from offset
  12 until a 0 byte; each length < 64 and must leave a byte after it; lowercased. Then need 4
  more bytes after the terminator with class 1. Type 1 with one label "next"/"mac" → 4-byte
  address 10.7.4.20 / 10.7.4.1. Type 12 with labels X.4.7.10.in-addr.arpa, X a decimal number
  and 10.7.4.X one of those two → name as one label + 0. Otherwise no local answer. Reply: id,
  $85 $80, QD 1, AN 1, NS 0, AR 0, the question bytes, answer C0 0C, type, class 1, TTL 3600,
  data length, data.

### 3.10 NetInfo over TCP (service on 111/986/987)
Keeps a byte buffer; each received chunk is appended and complete records answered (Part 5,
record marking); non-empty replies are sent. `close` callback unused; closed() drops `send`.

### 3.11 The alarm
Set by the first input frame (not after stop). It goes off when the first of these is due, and is
moved only for something due sooner; things put off meanwhile are found out when it goes off for
nothing. Then: if now ≥ route due, due := now + 30 s and announce the route (due at the start, so
the first frame brings an announcement, and again at once after a BOOTP reply); TCP connections
whose deadline has passed time out (4.6); UDP flows unused for 120 s are cancelled and removed; and
it is set again. **[compat]** (Until December 2026 these were looked at every 50 ms, 1,200 times a
minute; a quiet network now wakes the Mac 5 times.)

### 3.12 Stop, and letting go
Stop, synchronously: stopped := true; cancel the alarm; TCP stop (close every peer, clear the
table, no RST sent); force-cancel and clear UDP flows; close the echo socket. Later frames are
ignored. The public object is only a handle: work waiting on the queue keeps the gateway alive and
never the handle, whose deinit puts a stop on the queue and does not wait. So it may be let go from
any thread and with frames on their way. (Waiting there stopped the program when the queue itself
held the last reference.)

---

## Part 4 — Detailed behaviour: TCP (UserTCP)

Flags: FIN $01, SYN $02, RST $04, PSH $08, ACK $10. No window scaling, SACK or timestamps.

### 4.1 Emitting a segment
Source port = flow's destination port, destination port = guest port, sequence,
acknowledgement, data offset 5 + options/4, flags, window, checksum over pseudo-header
(source = flow's destination address, destination = guest address, protocol 6); emitIP from
the flow's destination address.

### 4.2 Segment input
Require ≥ 20 bytes; data offset ≥ 20 and ≤ length. Key = (guest source port, IP destination,
destination port); the guest's source address is not part of the key.
1. Existing flow: if SYN without ACK and the flow is established (or closed), close it without
   reset and continue as new; else hand the segment to the flow (4.4) and stop.
2. RST: ignore.
3. Only if SYN set and ACK clear: peer = in-process service if destination = gateway and a
   service is registered for the port; else a host TCP connection to host(for: destination)
   (3.7 mapping) with no-delay and a 30 s connect timeout.
4. No peer: reset — if ACK set: RST, seq = segment's ack, ack 0; else RST|ACK, seq 0, ack =
   seq + payload length + 1 if SYN or FIN. Window 0.
5. MSS: scan options from byte 20 to the data offset: kind 0 stops, kind 1 skips one byte,
   kind 2 (with 4 bytes available) gives the MSS; advance by max(2, length). Default 536;
   clamp to 64…1460. Create a flow (receive-next = seq + 1, random initial send sequence ISS,
   window = segment window) and connect it.

### 4.3 Flow connect
State connecting. Open the peer; its ready callback (ignored once closed):
- true while connecting → state opening; send SYN|ACK, seq ISS, MSS option 02 04 05 B4
  (1460), deadline := now + interval (initial interval 0.5 s).
- false: if host finished, ignore; if guest finished and established → host finished, pump;
  else close with reset.
So the guest's SYN is answered only once the host side has connected; refusal yields
RST|ACK (seq 0 while connecting, ack = receive-next).

Offered window = max(0, 65,535 − pending write bytes); every emitted segment records it as
"advertised" and carries ack = receive-next.

### 4.4 Flow input
- RST → close without reset.
- connecting or closed → ignore.
- opening: SYN → resend SYN|ACK and stop. Require ACK with ack = ISS + 1, else ignore. Then
  established; send-unacknowledged = send-next = send-highest = ack; deadline cleared;
  retransmissions 0.
- If ACK: acknowledgement processing (4.5) with plain = (no payload and no FIN).
- If established and seq = receive-next: payload (if guest not finished) → receive-next +=
  length, write to peer; FIN (if not already) → guest finished, receive-next += 1, write end
  to peer; ACK if payload or FIN. If seq ≠ receive-next and payload or FIN: send an ACK
  (duplicate). Out-of-order or overlapping segments are dropped whole; no window check.
- Finish check (4.6).

Write to peer: pending += max(bytes, 1); on completion (if not closed): pending −= that; on
failure unless host finished → close with reset; if advertised < MSS and offered ≥ MSS send a
window-update ACK; finish check.

### 4.5 Acknowledgements and sending
Acknowledgement a (32-bit signed differences):
- count = a − send-unacknowledged. If count > 0 and a ≤ send-highest: if host finished and
  count = buffered bytes + 1, the FIN is acknowledged (finish sent and acknowledged; count −=
  1). Drop count bytes from the send buffer; send-unacknowledged := a; send-next := max(send-
  next, a); duplicates 0; retransmissions 0; interval 0.5 s; deadline cleared; if the buffer is
  empty and the host not finished → peer.drained().
- Else if count = 0, plain, send-next ≠ send-unacknowledged and the window equals the stored
  one: duplicates += 1; at exactly 3 → resend.
- Store the window; pump.

Pump(probing = false), established only: offset = send-next − send-unacknowledged; while
offset < buffer: room = max(window, 1 if probing) − offset; stop if ≤ 0; send min(MSS,
remaining, room) bytes with ACK, plus PSH if they reach the buffer's end. When everything is
sent, the host has finished and no FIN was sent: send FIN|ACK, send-next += 1. Raise
send-highest. Deadline: cleared if nothing is outstanding and not (window 0 with data
buffered); else set to now + interval if unset. Then read.

Read: only if not already reading, host not finished, established and buffer < 128 KiB.
Completion (ignored once closed): append data; failure while the guest hasn't finished →
close with reset; completion or failure → host finished; pump.

Resend: send-next := send-unacknowledged; un-send an unacknowledged FIN; clear deadline;
pump(probing: true) (sends one byte into a zero window).

### 4.6 Timers, finishing, closing
- When the alarm goes off (3.11), each flow whose deadline has passed times out: retransmissions += 1;
  > 40 → close with reset (about five minutes); interval := min(2 × interval, 8 s); opening →
  resend SYN|ACK; else resend, and if no deadline is set while established with data
  outstanding or a zero window with data, set now + interval. **[compat]**
- Finish check: guest finished, FIN acknowledged and no pending writes → close without reset.
- Close(reset): once; if reset send RST|ACK (seq 0 while connecting else send-next, ack =
  receive-next, window 0); state closed; deadline cleared; peer closed; removed from the
  table if still its entry.

### 4.7 Peers
- Host peer: ready true on .ready, false on .failed or .waiting (a refused connection waits).
  Write sends data (end of stream when final); reports success = no error. Read receives 1 to
  65,536 bytes; reports (data, complete, error ≠ nil). drained no-op. Close removes the state
  handler and cancels.
- Service peer: open stores the queue, calls service.opened with `send` = enqueue deliver(data)
  and `close` = enqueue deliver(end) on the queue (weakly referencing the peer), then
  enqueues ready(true). deliver: ignored once closed or finished; append; finished := end; if a
  read is waiting and there is data or the end, hand over everything. write: non-empty data →
  service.received; final → closed, service.closed(), finished, a waiting read gets (nil,
  end); completion true is enqueued. read: data or end available → immediate; else wait.
  drained → service.drained() unless closed. close: drop the waiting read; if not closed →
  closed, service.closed(). A guest FIN therefore ends the service and the gateway FINs back
  after any queued output.

---

## Part 5 — Detailed behaviour: NetInfoServer

### 5.1 Domain **[compat]**
Constructed from machine m, address a, gateway name g, gateway G, name server N. Directory IDs
are indices; instance is always 1; children listed in index order.

| ID | Parent | Properties (key: values, in order) |
|---|---|---|
| 0 | — | master: "g/network"; trusted_networks: first three dotted octets of a |
| 1 | 0 | name: locations |
| 2 | 1 | name: ntp; server: g; host: g |
| 3 | 1 | name: resolver; nameserver: N |
| 4 | 0 | name: machines |
| 5 | 4 | name: m; ip_address: a; serves: "m/local" |
| 6 | 4 | name: g; ip_address: G; serves: "./network" |
| 7 | 0 | name: mounts |

#### NetInfo domain: evidence

What the domain holds is NeXT's own layout: NeXT's NetInfo documentation on the NeXTSTEP 3.3
Developer disk describes the root's `master` and `trusted_networks` properties and the `serves`
property of the directories under `/machines`; the system's `/etc/rc` says "NeXT's ntpd has
been modified to acquire the NTP server configuration from NetInfo (the /locations/ntp
directory)", and its `ntpd` carries the names `server` and `host` beside that path. Which
directories a starting system asks this domain for was logged on MacXT itself (December 2026,
NeXTSTEP 3.3): `machines` (then the two machines, by name, and every `serves`), `locations`
(then `resolver`, `ntp`, `sendmail`, `snmp`), `mounts`, `users`, `groups`, `printers`. The
domain answers for the first three and has nothing to say about the others, which the guest
has in its own local domain. The order is by name at each level; of the two machines the
guest comes first.

Ports: port mapper 111, binder 986, NetInfo 987. Programs: port mapper 100000, bootparams
100026, binder 200100001, NetInfo 200100000.

### 5.2 XDR
long = 4 bytes; opaque = length + bytes + zero pad to 4 (read: length ≤ 4,096 and available,
else fail); string = opaque UTF-8; names = count + strings; properties = count + (key string
+ names) each; identifier(i) = long i + long 1.

### 5.3 reply(to call) → bytes or nil
Parse xid, msg type = 0, RPC version = 2, program, version (never checked), procedure, cred
flavor + opaque, verifier flavor + opaque; failure → nil. Header H = xid, 1, 0, 0, 0
(accepted, null verifier). Arguments = the rest.
- Port mapper procedure 5 (CALLIT): parse program, version, procedure, opaque args; perform;
  only a result is answered: H + 0 + long port(program) + opaque(result); anything else → nil.
- Otherwise perform: result → H + 0 + result; no procedure → H + 3; garbage → H + 4; nil → H +
  1 (program unavailable).
port(program): port mapper or bootparams → 111; binder → 986; else 0.

perform(program, procedure):
- Procedure 0 of port mapper, binder, NetInfo → empty result.
- Port mapper 3 (GETPORT): long program (else garbage) → long port(program). Other → no
  procedure.
- Bootparams 1 (WHOAMI): string m + string "" + long 1 + the gateway's four octets each as a
  long. Other → no procedure.
- Binder 3 (GETREGISTER): string tag (else garbage); "network" → 0, 987, 987; else long 19.
- Binder 4 (LISTREG): 0, 1, string "network", 987, 987, 0.
- Binder 8 (BIND): long, string, string tag (else garbage); "network" → long 0; else nil.
- Binder other → no procedure. NetInfo → 5.4. Any other program → nil.

### 5.4 NetInfo procedures (status codes: 0 ok, 1 bad id, 5 no directory, 6 no property,
11 network root)
- 1 STATISTICS: properties [("checksum", [decimal Σ(ID + 1)])] with no status (36 for this
  domain). 2 ROOT: 0 + id(0). 22 RPARENT: 11.
- Others first read a directory ID (number, instance ignored; missing → garbage); out of range
  → result 1.
- 3 SELF: 0 + id. 4 PARENT: none → 11; else 0 + long parent + id(self).
- 7 READ: 0 + id + properties. 9 CHILDREN: 0 + count + child numbers + id.
- 10 LOOKUP key value (garbage if missing): children having that value under that key; none →
  5; else 0 + count + numbers + id.
- 11 LIST key: 0 + child count + per child: number + (1 + names(values) if it has the key, else
  0) + id.
- 14 READPROP index: out of range → 6; else 0 + names(values) + id.
- 17 LISTPROPS: 0 + names(keys) + id.
- 28 LOOKUPREAD key value: first matching child → 0 + id(child) + properties; none → 5.
- Anything else (all writes) → no procedure.

### 5.5 Record marking (TCP)
replies(in buffer): while ≥ 4 bytes remain: mark = long; length = mark AND $7FFFFFFF; if the
last-fragment bit is clear or length > 65,536 → discard all remaining input and stop; if the
record is incomplete stop; else answer it (if a reply exists, output long(reply length OR
$80000000) + reply) and consume it. Consumed bytes are removed; a partial record stays.

---

## Part 6 — Test files

| Test | Behaviour pinned |
|---|---|
| `arpThroughPublicFrameInterface` | ARP request for 10.7.4.1 from 10.7.4.20 gets an ARP reply (op 2) with sender IP 10.7.4.1, target MAC/IP the requester; sent count 1. |
| `netInfoIsFoundTheWayNeXTSTEPLooksForIt` | CALLIT WHOAMI reply bytes; CALLIT BIND "network" answered, other tag and unknown program silent; GETPORT 986 and 0; GETREGISTER; non-calls nil; program unavailable, no procedure, garbage codes. |
| `netInfoDomainCanBeRead` | NULL, ROOT, RPARENT, PARENT, READ, CHILDREN, LISTPROPS, LOOKUP, LOOKUPREAD, READPROP, LIST byte layouts; no directory, bad id, write refused; STATISTICS checksum "36", independent of names. |
| `netInfoDomainRelationshipsAndConfiguration` | Eight directories, child lists, parent links, values for a custom configuration. |
| `netInfoAnswersCallsOverAConnection` | Record marking with a partial second call; a non-final record discards the input. |
| `internetChecksumMatchesTheReference` | Lengths 0–65,535 (odd and even), initial sums 0, $1234, $3FFFC, arrays and slices at an odd start: equal to an RFC 1071 reference; the RFC's example gives $220D. |
| `internetChecksumBenchmark` | Opt-in (`MACXT_NET_BENCHMARK=1`, release with `-Xswiftc -enable-testing`): 100,000 changing 1,500-byte packets. Reference: 4.68 s → 4.7 ms, same total. |
| `netInfoBatchedRecordsPreserveRepliesAndPartialInput` | 256 batched calls at every split point; bad marks discard the rest; zero-length and garbage records produce no reply. |

## Part 7 — Not modelled
Reassembly of guest IP fragments; protocols other than ICMP echo/mask, UDP and TCP; inbound
connections from outside; TCP urgent data, window scaling, SACK, keep-alive; IPv6; NetInfo
writes and any domain beyond the fixed one; DHCP lease state (every request gets the same
answer); ICMP errors to the guest for unreachable UDP destinations.
