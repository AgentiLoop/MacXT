# MacXTCore: comparisons with Previous and MacXT_pre2

## Expanded comparison and private extraction

MacXTCore now lives in private `AgentiLoop/MacXTCore`, pinned by MacXT's root
`Package.swift` to `43117e4283092a4b7ea739a07103cb9e71168ccd`. Its source and existing
tests were copied unchanged from MacXT `d258b040c240dd8a0ecf9d75b84e1788cea31724`;
the embedded package was removed. MacXTCore is now public; no private-repository access is required.

The expanded report is `Documentation/COMPARISON.md` in that repository. It records
source inspection of all 24 Core production Swift files against an actual SVN
`export -r 1897` of Previous and pre2 `c31a12b85dff24fa62e060590020d7450330c795`.
This is broader than the historical review below, not exhaustive runtime validation.

The report identifies source-level inconsistencies in windowless output status,
ROM-probe CPU selection, argument handling, stale forwarded-port notices, and disk
label checksum folding. It also records unverified lifecycle/media risks and
intentional differences. No production fixes were made in this extraction/comparison
pass; findings must be reproduced and tested before correction.

Validation: extracted Core's 16 tests pass; MacXT's Release build passes with the
remote dependency. The pre-extraction 500-test run had 10 issues (nine KMS/turbo and
one first-aid lock failure). The post-extraction run had the same nine KMS/turbo
issues; the first-aid failure did not recur. The integration suite is not green.
Logs are in `/tmp/macxt-core-extraction/{root-baseline,integration-tests,integration-build}.log`.

## Historical bounded review

The following report describes the pre-extraction tree at `d258b04`; its
`Packages/MacXTCore` paths are historical. Its no-production-change conclusion
applies only to its narrow scope, not the new report's findings.

## Scope and result

This review covers app-side pause requests, reset dispatch, and pacing. It is not an exhaustive review of MacXTCore, a hardware reset audit, or a clean-room provenance determination. MacXT_pre2 is the preferred behavioral reference; architectural differences alone do not justify replacing working code.

No production behavior change was justified by this bounded comparison. Two regression tests were added to preserve the existing pause/reset contracts.

## References inspected

- Current Core: `Packages/MacXTCore/Sources/MacXTCore/Emulator.swift:57–86,187–230,254–289` and `GuestPace.swift:14–104`.
- Local pre2: `../MacXT_pre2/Sources/MacXT2/ProcessorPace.swift:28–56` and `EmulationSession.swift:66–82,245–250`.
- Previous: downloaded `src/main.c` and `src/reset.c` from the SourceForge SVN trunk into `/tmp/macxt-core-review/`. Requests used the query parameter `?p=1897`; this report does not certify that parameter as an immutable SVN export. Line references below identify the downloaded files, not every revision of trunk.

## Findings

### Pause and input

Previous pauses timing, sound, and NextBus, adjusts mouse capture, and resets GUI keys when resuming (`main.c:109–159`). Its non-rendering-thread event-handler branch polls every 20 ms while paused (`main.c:213–220`).

Core instead waits on an `NSCondition`; its paused worker publishes state and waits without executing a guest slice (`Emulator.swift:187–198,207–230`). Its request queue suppresses new presses while paused, retains releases, and combines adjacent mouse movement (`Emulator.swift:69–86`). These are different app architectures, not evidence that Core should adopt Previous's polling or GUI-key reset mechanism.

The inspected pre2 lifecycle starts a worker and audio, and waits for the worker to stop before stopping audio (`EmulationSession.swift:66–82`). That lifecycle excerpt does not establish equivalent pause semantics. Audio and mouse-capture parity remain outside this review's conclusions.

### Reset

Previous distinguishes cold initialization from common device reset and exposes cold/warm entry points (`reset.c:45–80,90–102`). Core consumes a reset request once, dispatches it before the paused branch, delegates to `machine.reset()`, and restarts pacing (`Emulator.swift:82–86,207–225,281–289`). This review checks dispatch and timing-state handling, not equivalence of all underlying device reset effects.

### Pacing

Core uses free, exact, and disk pacing modes, with input/network/display-dependent lead limits. Restart replaces the pacing state and sets a new host deadline (`GuestPace.swift:14–104`).

Pre2 adjusts instruction timing using host/emulated-time ratios (`ProcessorPace.swift:28–56`). Its session advances a deadline, sleeps when ahead, and abandons a backlog greater than 200 ms (`EmulationSession.swift:245–250`). These policies are not interchangeable with Core's guest-lead scheduler. No scheduler replacement was made.

## Regression coverage and validation

Added `Packages/MacXTCore/Tests/MacXTCoreTests/PauseAndResetTests.swift`:

- `restartingGuestPaceDiscardsPauseAndResetTimingDebt` checks restart after network/input/display/exact-mode activity, the new deadline and wake policy, and subsequent free pacing (`:4–24`).
- `pausedRequestsRetainReleaseButConsumeResetOnlyOnce` checks one-shot reset consumption, suppression of a new press, and retention/delivery of a release across resume (`:26–41`).

`swift test --package-path Packages/MacXTCore -c release` passed all 16 tests after the additions; the baseline passed 14. Logs: `/tmp/macxt-core-review/baseline.log` and `/tmp/macxt-core-review/core-tests.log`. These unit tests do not establish complete emulator compatibility or guest boot success.
