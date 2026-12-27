# MacXTServices comparison — source review complete; follow-ups recorded

## Rule and scope

Compare current behavior, not historical origin. When MacXT matches Previous,
check `../MacXT_pre2`; leave behavior unchanged when all three agree, otherwise
prefer applicable pre2 behavior and test it. Preserve licenses and qualifications.
This report is not a clean-room certification or publication approval.

The candidate is `Packages/MacXTServices`, which exports `UserModeNetwork` with
no package dependencies. Core supplies Ethernet integration (see `SERVICES_INDEPENDENCE.md`).
The local comparison tree is `/tmp/prev-cmp/previous-trunk/src`.

## Completed before package work

On December 26, 2026, `zsh Bundle/make-app.sh` completed with exit 0, including
its Universal build and signature verification. Log: `/tmp/macxt-fresh-app-build.log`.
The freshly built `.build/MacXT.app` was launched; PID 79409 used that bundle's
executable and the main window was visible. No guest was started by this task.
This app build preceded the network change below.

## NTP request mode — adopt pre2

- MacXT's original `GatewayServices.swift:47–54` always answered a 48-byte request
  in server mode, regardless of the request mode.
- Previous's `slirp/ntp.c:63` also emits server mode; `slirp/ntp.c:95–100` gates
  requests by destination and version, not request mode.
- pre2's `Sources/NeXTNetwork/VirtualNetwork.swift:356–365` maps active-peer mode 1
  to passive-peer mode 2, maps client mode 3 to server mode 4, and ignores other modes.
- MacXT now follows that mode selection while retaining its existing timestamp,
  version, precision, source-address and reference-ID behavior.
  Current code: `Packages/MacXTServices/UserModeNetwork/Sources/UserModeNetwork/GatewayServices.swift:47–60`.
- Added `Packages/MacXTServices/UserModeNetwork/Tests/UserModeNetworkTests/TimeServiceTests.swift:5–29`:
  covers all eight request modes, response mode/version, ignored non-request modes,
  and the echoed originate timestamp.

Verification: `swift build --package-path Packages/MacXTServices --build-tests -j 2`
passed. The focused `timeRepliesUseTheRequestMode` test passed, 1 test in 0.001 s,
exit 0. Logs: `/tmp/macxt-services-ntp-build.log`, `/tmp/macxt-services-ntp-after.log`.
The pre-change regression execution was blocked by the occupied test slot; no
pre-change failing test run is claimed. The focused post-change test was bounded
at 30 seconds and did not launch a competing full suite.

## BOOTP destination — adopt pre2

Before this change, `GatewayUDP.swift:36–38` intercepted every destination on port
67, as Previous does in `slirp/udp.c:144–147`. pre2 gates BOOTP on the gateway or
broadcast (`VirtualNetwork.swift:263–269`), including limited broadcast, subnet
broadcast and the subnet address (`VirtualNetwork.swift:174–177`). Current
`GatewayUDP.swift:37` now applies that rule with MacXT's existing network constants.

`Tests/UserModeNetworkTests/BootServiceTests.swift:4–26` covers four accepted
addresses and two other local addresses. Before the fix it failed with two
unexpected replies (exit 1); after the fix the package suite passed. This tests
handler routing, not delivery to an external BOOTP server.

## Source-review inventory and dispositions

Abbreviations: **Current** is
`Packages/MacXTServices/UserModeNetwork/Sources/UserModeNetwork/`; **pre2** is
`../MacXT_pre2/Sources/NeXTNetwork/`; **Previous** is
`/tmp/prev-cmp/previous-trunk/src/slirp/`. References in this section use those roots.

This bounded source review covers the following behavior in all 16 current files;
it is not proof of full protocol equivalence or branch coverage. NTP, BOOTP, and
the resolver follow-up below are shipped substitutions. Other deferred findings are not fixes.

| Current evidence | Reference comparison and disposition |
| --- | --- |
| `UserNetwork.swift`, `Gateway.swift`, `GatewayUDP.swift` | **Adopted pre2 resolver refresh** (`VirtualNetwork.swift:289–314`): discover the first IPv4 resolver per request, reuse unchanged endpoints, replace changed routes, preserve explicit overrides, and omit the public-server fallback. The former startup snapshot matched Previous `slirp.c:158–160`; it has been removed. Deterministic coverage is in `ResolverTests.swift`. |
| `Gateway.swift:118–150` | Current proxies ARP beyond the gateway. Previous limits replies to configured special addresses (`slirp.c:577–605`); pre2 answers only its gateway (`VirtualNetwork.swift:155–159`). **Not a Current=Previous match**; retain current topology. IP checksum rejection exists in Previous `ip_input.c:110–113` and pre2 `Packets.swift:90–93`, not this current ingress path: separate validation follow-up. |
| `GatewayICMP.swift:7–21,43–49` | Current local echo/mask handling and external relay. Previous validates ICMP checksum (`ip_icmp.c:98–100`). pre2 filters external echo identifiers and preserves the originating guest address (`VirtualNetwork.swift:535–542`), unlike the displayed current receive path. **Separate checksum/relay-isolation follow-ups**, not verified match-substitutions. |
| `GatewayServices.swift:17–43,47–100` | **Adopt NTP modes**. Retain BOOTP's copied request with changed guest/server addresses, also present in pre2 `VirtualNetwork.swift:328–345`; Previous instead sets relay address explicitly (`bootp.c:190–193`). Retain the one-hop RIP default entry, also in pre2 `VirtualNetwork.swift:374–381`. DNS disposition below. |
| `GatewayUDP.swift:23–85` | **Adopt BOOTP destination gating**. Current uses connected flows and drops empty received payloads (`70–85`). Previous `socket.c:446–484` accepts nonnegative datagram lengths and emits ICMP on errors; pre2 `HostSocket.swift:94–102` also accepts empty datagrams. **Current differs from both**; empty-payload/error handling remains separate work. |
| `Reassembly.swift:7–42` | Current has an eight-packet bound, overlap rejection and no age field. Previous expires fragment TTL (`ip_input.c:276,449–466`); pre2 expires after 30 seconds (`VirtualNetwork.swift:64,320–323`). **Current differs from both**; expiration remains a follow-up, not an automatic replacement of overlap policy. |
| `UserTCP.swift:62–102` | Current emits checksummed segments but input checks lengths without checksum rejection. Previous `tcp_input.c:298–304` and pre2 `Packets.swift:220–225` reject bad checksums. **Separate validation follow-up**; retain current connection integration. |
| `TCPFlow.swift:156–211,224–235` | Error handling, ACK window updates and retry bounds: detailed dispositions below. No speculative state-machine replacement. |
| `Outbox.swift:38–80` | Current tracks highest transmitted bytes and bounds ACKs. pre2 also bounds ACKs by highest sent (`RelayedConnection.swift:108–110,152–174`); Previous tracks `snd_max` (`tcp_output.c:487–519`). **Retain** current bounded stream; its caller's window update is separate. |
| `StreamPeer.swift:11–62,65–100` | Current Network.framework/service adapters; pre2 uses socket pairs and POSIX I/O (`HostSocket.swift:25–30,71–83`), Previous uses socket reads (`socket.c:98–200`). **Retain architecture**; these are not interchangeable APIs. |
| `GuestService.swift:8–17` | Current public callback contract versus pre2's socket-backed directory connection (`DirectoryServer.swift:309–359`) and Previous's accepted socket handlers (`rpc/tcpsocket.c:119–137`). **Retain** the callback interface, not an asserted duplicate. |
| `ForwardedPorts.swift:13–25,62–100,147–198` | Current parsing, loopback listener and session-scoped passive FTP rewrite. pre2 also parses positive port pairs (`VirtualNetwork.swift:38–41`) and binds loopback (`HostSocket.swift:33–38`). Previous's RPC listener binds loopback too (`rpc/tcpsocket.c:64–84`) but serves a different purpose. **Retain** current API/lifetime; no three-way FTP equivalence claim. |
| `NetInfo.swift:31–45,128–179,280–299` | Ports, dispatch and framing: detailed dispositions below. **Retain for this pass**, with explicit interoperability follow-ups. |
| `RemoteProcedures.swift:15–28,81–141` | Current call/auth parsing, dispatch and duplicate cache; pre2 parses corresponding call fields (`DirectoryServer.swift:78–87`) and mapper calls (`VirtualNetwork.swift:416–449`); Previous GETPORT searches registrations (`rpc/portmap.c:31–58`). **Retain** asynchronous API/cache. Current GETPORT consumes but does not check requested version (`94–95`); no new version guarantee claimed. |
| `WireFormat.swift:9–24,28–89` | Current readers/writers/checksum arithmetic versus pre2 packet checksums (`Packets.swift:90–138,160–178,220–261`) and Previous's ingress checks above. **Retain** output machinery; output checksums do not establish input validation. |
| `XDR.swift:14–45,61–79` | Current big-endian words/padded opaque fields; pre2 has corresponding operations (`DirectoryServer.swift:20–34,44–59`); Previous handles big-endian words (`rpc/xdr.c:60–79`). **Retain** current optional failure and 4096-byte default opaque limit, not a less constrained reader. |

### DNS: correct the earlier candidate

Current `GatewayServices.swift:81–92` answers guest/gateway A/PTR, not the separate
DNS address. Previous registers localhost, gateway, guest and DNS
(`rpc/dns.c:402–405`); pre2 handles gateway/guest PTR
(`VirtualNetwork.swift:384–401`). Adding a DNS-address record is therefore **not**
a Current=Previous match trumped by pre2. Keep the records; resolver refresh is
the separately implemented pre2 substitution above.

### TCP: observations are not fixes

- Current updates `guestWindow` even after a meaningless ACK
  (`TCPFlow.swift:166–181`). pre2 rejects out-of-range ACKs before updating it
  (`RelayedConnection.swift:152–160`); Previous guards window ordering
  (`tcp_input.c:1291–1303`). **Current differs from both**. A focused ACK/window
  regression is still needed; the outbox alone does not resolve this finding.
- Current suppresses certain write errors after outgoing EOF and read errors after
  guest FIN (`TCPFlow.swift:156–161,206–212`). pre2 aborts on socket errors
  (`RelayedConnection.swift:215–231`). Previous routes read failure through
  `tcp_sockclosed` (`socket.c:163–171`), which transitions established connections
  to FIN_WAIT_1 (`tcp_subr.c:342–364`). These are **not equivalent state mappings**;
  no blanket abort substitution was made without half-close tests.
- Current bounds retransmissions (`TCPFlow.swift:224–230`); pre2 also bounds them
  and advances a one-byte zero-window probe (`RelayedConnection.swift:246–289`).
  Previous has a distinct persist path (`tcp_output.c:103–153`). Do not claim pre2
  automatically repairs persistence behavior; retain pending targeted tests.

### RPC: registration and framing ambiguity resolved

Current returns no mapper port for NetInfo (`NetInfo.swift:40–45,157–159`), while
pre2 maps its directory program (`DirectoryServer.swift:153–158`). Previous's
initial table is insufficient evidence: `rpc/netinfobind.c:34–68` builds/registers
both NetInfo transports; `rpc/portmap.c:46–56` searches that list. **Current differs
from both**. Mapper discovery remains a follow-up, not established shared behavior.
Ports differ too: current 986/987 (`NetInfo.swift:31`), pre2 712/711
(`DirectoryServer.swift:107–108`), Previous NetInfo 1043 (`rpc/netinfo.h:6`). Do not
replace exposed ports on the earlier unverified match claim.

Current rejects nonfinal RPC fragments (`NetInfo.swift:280–299`); pre2 accumulates
them with a 65536-byte total bound (`DirectoryServer.swift:338–359`). Previous masks
the final bit and waits for the first fragment's length before invoking its
listener (`rpc/csocket.c:138–162`; C++ `nfs/CSocket.cpp:133–153`), rather than matching
current's explicit rejection. **Not a verified match-substitution**; multifragment
support remains separate interoperability work.

Current NetInfo ignores the parsed version (`NetInfo.swift:131–159`); pre2
dispatches by program/version (`DirectoryServer.swift:167–172`). This remains a
source finding, not a reproduced guest failure or shipped fix.

## Verification completed

Tests ran serially after the test slot cleared; no other test process was interrupted.

| Run | Result | Log |
| --- | --- | --- |
| Package after NTP | 33 reported tests, 4.046 s, exit 0 | `/tmp/macxt-services-comparison-tests.log` |
| Root after NTP | 500 tests / 14 suites, 49.242 s, exit 0 | `/tmp/macxt-services-comparison-integration.log` |
| BOOTP regression before fix | 1 test, two failed expectations, exit 1 | `/tmp/macxt-services-boot-before.log` |
| Package after BOOTP | 34 tests, 3.961 s, exit 0 | `/tmp/macxt-services-comparison-final-tests.log` |
| Root after BOOTP | 500 tests / 14 suites, 49.538 s, exit 0 | `/tmp/macxt-services-comparison-final-integration.log` |

Commands: `swift test --package-path Packages/MacXTServices -j 2` and
`swift test -j 2`; the pre-fix run selected
`--filter bootRequestsAreOnlyAnsweredForGatewayAndBroadcasts`.
These passes supersede the occupied-slot blocker. Configured skips and unexercised
live-network/guest-boot behavior are not counted as verified.

## Publication and remaining work

The source inventory is complete at the scope above, but **resolution of all
applicable differences is not complete**: resolver refresh now follows pre2,
while the separate protocol-validation/interoperability findings remain. The extraction
plan's comparison-and-resolution step must therefore remain in progress.

No standalone package was published or pushed in this pass, no consumer manifest
was switched, and no embedded sources were removed. Standalone export, license
and excluded-name checks remain future extraction gates. Existing provenance and
license qualifications are unchanged. Package-directory tests are not verification
of an extracted repository. No live-network or guest-boot verification is claimed.


## Pre2 resolver follow-up — verified

Resolver selection now follows `../MacXT_pre2/Sources/NeXTNetwork/VirtualNetwork.swift:289–314`:
read the first IPv4 nameserver when needed, preserve explicit overrides, reuse an
unchanged route and replace a changed endpoint. No resolver means no forwarded
request, not an automatic public-server fallback. IPv4 parsing additionally rejects
malformed component counts. Existing network addresses and independent packaging remain.

`ResolverTests.swift` checks parser selection, changing/missing resolvers, route
reuse/replacement and explicit overrides using injected resolver values and loopback
endpoints. No host DNS settings were changed; no live network-switch test is claimed.

- Embedded package: 40 reported tests, exit 0, 3.986 seconds.
- Fresh isolated package: empty dependency graph; Debug 40 reported tests in
  3.981 seconds, Release 40 in 1.037 seconds, both exit 0. Five opt-in benchmarks
  skipped in each configuration.
- Root integration: 500 reported tests in 14 suites, exit 0, 51.171 seconds.
- Logs: `/tmp/services-pre2-dns-tests.log`, `/tmp/services-pre2-dns-root.log`,
  `/tmp/services-pre2-dns-isolated-debug.log`, `/tmp/services-pre2-dns-isolated-release.log`.

This supersedes the earlier deferred resolver finding and earlier test counts,
not the other separately recorded protocol/interoperability follow-ups.
