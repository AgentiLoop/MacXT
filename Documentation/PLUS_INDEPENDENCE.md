# MacXTPlus independence

## Scope

MacXTPlus is dependency-free (`Packages/MacXTPlus/Package.swift:21`).
MacXTMachine is deliberately unchanged; its dependency review remains separate.
This is a dependency-boundary extraction, not a complete behavioral comparison
of every Plus module against Previous/pre2, and not a publication.

## Boundaries

- Core owns XP board setup and its reset/clock integration tests:
  `Packages/MacXTCore/Sources/MacXTCore/N11ClockIntegration.swift:5–10`.
  Plus retains clock naming.
- Core owns guest-service conformances and printer/clipboard registration:
  `Packages/MacXTCore/Sources/MacXTCore/PlusNetworkIntegration.swift:8–25`.
  Plus exposes concrete services with their existing lifecycle methods.
- Core owns the BPF Ethernet attachment conformance:
  `Packages/MacXTCore/Sources/MacXTCore/LANBridgeIntegration.swift:5`.
  LANBridge has a local 512-frame FIFO with overflow, wakeup and counter tests.
- Core owns shared-folder RPC registration, dispatch queue, call/result conversion,
  and announcements:
  `Packages/MacXTCore/Sources/MacXTCore/SharedFolderIntegration.swift:6–30`.
  The folder accepts transport-independent calls; its XDR implementation is local.
- Copied/adapted queue and XDR code retains attribution and the MIT license in
  `Packages/MacXTPlus/THIRD_PARTY_NOTICES.md:1–32`. No new origin certification is made.

## Verification

Runs were serial, checking actual test executable names before starting. A broad
`pgrep -f` also matched another session's shell command text; that was not treated
as evidence that its tests were running. When a real `swift-test` process was
present, the root run waited until the test lane cleared. No other session's
process was interrupted.

- Fresh-scratch standalone build: passed, using `/tmp/macxt-plus-independent-build`.
- `swift package --package-path Packages/MacXTPlus show-dependencies`:
  `No external dependencies found`.
- Fresh-scratch standalone Plus tests: 121 reported tests, 9 opt-in skips,
  no failures. Log: `/tmp/macxt-plus-independent-tests.log`.
- Core tests: 14 tests passed, including moved XP reset coverage, browser
  registration, and shared-folder RPC success/error translation.
  Log: `/tmp/macxt-plus-core-tests.log`.
- Root integration: **500 tests in 14 suites passed**, 51.269 seconds.
  Log: `/tmp/macxt-plus-root-tests.log`.
- Root debug build passed. Log: `/tmp/macxt-plus-independent-core.log`.
- No former Services/Chips/Dimension/i860 imports remain in Plus source or tests.
- `git diff e6645b7 -- Packages/MacXTMachine` was empty.
- `git diff --check` passed.

The opt-in skips include throughput benchmarks and the live bridged-ARP check;
this does not claim real wired-network validation. No universal Release app build
or app launch was performed as part of this extraction.

## Limited pre2 inspection

Read `/Users/toddbruss/Documents/GitHub/MacXT_pre2/Sources/NeXTNetwork/FileServer.swift:21–30,109–153`
and `ClipboardServer.swift:129–143` during this work. The former has the same
NFS/mount program numbers and export path, but mount port 713 rather than the
current 635, and its export handler accepts procedures 5 and 6. Its duplicate
reply list excludes WRITE (procedure 8), unlike the current changing-procedure
set. The older clipboard uses rsh on port 514, not the current guest program's
port 3336 connection. These are recorded differences, not claims of equivalence.
This extraction preserves the existing current protocols and does not substitute
that older clipboard transport or change RPC behavior. A full applicable
Previous/pre2 behavioral review remains separate from the verified independence.
