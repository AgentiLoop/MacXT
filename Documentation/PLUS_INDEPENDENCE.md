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

## Initial pre2 inspection and follow-up

The extraction initially recorded pre2's mount port 713 versus current 635,
its export procedures 5 and 6, its duplicate-reply exclusion of WRITE, and its
incompatible rsh clipboard transport. That limited inspection was not a
Previous comparison and did not establish parity.

The follow-up is recorded in `Documentation/PREVIOUS_COMPARISON_PLUS.md`.
It compared representative boundaries across all eleven Plus modules and applied
three reviewed changes: the mount export alias, rejection of zero-computed NVRAM
checksums, and nonblocking image open before regular-file validation. Existing
clipboard and other incompatible protocols were retained. MacXTMachine remains
unchanged and Plus remains dependency-free. The follow-up passed serial Plus,
Core and root tests; its exact counts, evidence and limitations are in that report.
This is a bounded review, not exhaustive behavioral equivalence.
