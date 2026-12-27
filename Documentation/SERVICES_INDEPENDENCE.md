# Services dependency independence

MacXTServices now has no package dependencies. UserModeNetwork owns an internal
frame queue instead of importing MB8795Ethernet. The queue is adapted from the
MIT-licensed MacXTChips implementation; its provenance is recorded, not reset.
Core supplies `UserNetwork`'s `NetworkAttachment` conformance in
`Packages/MacXTCore/Sources/MacXTCore/UserNetworkAttachment.swift`.

The sibling MacXTServices candidate has the same updated module files and an
independent manifest. Its export hashes were refreshed. No MacXT consumer manifest
was switched to the sibling candidate, and no other packages were decoupled in
this scoped change.

## Verification

- Embedded package: 37 reported tests, exit 0, 4.092 seconds.
- Fresh standalone copy without build caches or sibling packages: dependency
  graph empty; Debug and Release tests exited 0 with 37 reported tests in
  3.972 and 1.047 seconds respectively. Five opt-in benchmarks skipped in each.
- Frame queue regression covers capacity, FIFO/wraparound, counts, retained
  frames, and reentrant arrival notifications.
- Root product build passed; root tests exited 0 with 500 reported tests in
  14 suites, 52.464 seconds. Configured skips remain unverified scenarios.
- Tests ran serially; no competing test suite was interrupted.

Logs: `/tmp/services-independent-{embedded-tests,isolated-debug,isolated-release,root-tests,core-build}.log`.

This resolves Services' dependency blocker, not the comparison report's remaining
protocol findings or provenance qualifications. No Previous-free claim, real-guest
validation, push, or publication is made.