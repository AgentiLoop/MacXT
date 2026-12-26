# MacXTServices extraction comparison — in progress

## Rule and scope

Compare current behavior, not historical origin. When MacXT matches Previous,
check `../MacXT_pre2`; leave behavior unchanged when all three agree, otherwise
prefer applicable pre2 behavior and test it. Preserve licenses and qualifications.
This report is not a clean-room certification or publication approval.

The candidate is `Packages/MacXTServices`, which exports `UserModeNetwork` and
uses `MB8795Ethernet` from MacXTChips (`Package.swift:9–20` in that package).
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

## Remaining gates

MacXTServices baseline/full suite and root integration have not run for this change:
other Mach5 test processes remained active through two five-minute waits. No other
session's processes were interrupted. The test sources compile; this is not a full
suite pass.

Read-only delegated reviews raised further packet, TCP, UDP, BOOTP, DNS and RPC
candidates. Their retained summaries are `.agent/subagents/6FA63551.md`,
`.agent/subagents/C7B27C8B.md` and `.agent/subagents/F8333302.md`. Those summaries
are leads, not independently verified fixes or a completed comparison. Inspect
and reproduce applicable candidates before changing behavior; do not blindly
replace newer behavior with a reference implementation.

No standalone MacXTServices checkout or public repository was created, no consumer
manifest was switched, and no embedded sources were removed. Export, excluded-name
scan, byte-identical license verification, standalone tests and integration tests
remain gates. No live-network or guest-boot verification is claimed.
