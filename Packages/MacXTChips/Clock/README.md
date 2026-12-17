# RTC latch reuse

## Cycle 35

`Sources/MC68HC68T1Clock/RTCSerial.swift:68–72,229–234,270–278` now keeps
an optional effective-second key for the existing seven time registers. A latch
still samples `readSeconds()` and adds the guest offset before comparing the key.
An unchanged instant reuses the encoded registers instead of recalculating the
calendar and rewriting the array. Every guest time-register write invalidates the
key, including weekday writes that do not change the instant and hour-mode writes.
The clock's host-following policy, serial shift state and public API are unchanged.
The key is value state and therefore travels with copied chips.

`Tests/MC68HC68T1ClockTests/LatchTests.swift:25–84` covers repeated latches,
weekday normalization at the same instant, 12-hour mode changes, stopped writes,
restart/reset, copied-chip mutation, forward/backward time and partial serial reads.
Fixed expected epoch bytes test invalidation independently; the time-transition
matrix compares a reused chip with a freshly latched chip. Existing RTC tests cover
all hours, years, RAM, partial writes, guest offsets and live-host following.

## Measurement

Run from `Packages/MacXTChips`:

```
MACXT_RTC_LATCH_BENCHMARK=1 swift test -c release --filter rtcLatchBenchmark
```

`LatchTests.swift:86–109` measures 131,072 calls to `startInterface()` with a
pinned time override assigned each iteration. Each instant is repeated 1, 64 or
131,072 times. One warm-up precedes seven samples; initialization, final seven-byte
comparison and destruction are excluded. Division, override assignment and latching
are timed. Only the final registers are verified in each timed sample; intermediate
transitions are exercised separately by the regression tests. Runs are separate
from suites but not isolated from all host activity.

| Repetitions per second | Original median ms | Candidate ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| 1 | 1.709083 | 1.544042 | 1.573292 |
| 64 | 1.731750 | 0.516167 | 0.509583 |
| 131,072 | 1.730833 | 0.477708 | 0.453917 |

This is a synthetic latch benchmark, not a measured guest polling distribution.
It excludes serial bit exchange, host Date sampling, board dispatch and guest
execution. No whole-emulator, boot, CPU, power or process-memory benefit is claimed.
The additional optional integer increases stored chip state; its whole-machine
copy cost has not been measured. The every-second-changing case showed no regression
in these runs; its small difference should not be treated as a general speedup.

Validation: Chips Debug/Release suites, separately enabled benchmark, all 397
reported root Release tests, Release MacXT product build, and both Swift analyses
passed. One missing `try` in the new test was fixed before baseline validation.
Commits: `960333c` regression/baseline, `0a52e77` latch reuse.
Logs: `/tmp/macxt-c35-*.log`. No guest disks or running emulator were used.
Do not repeat this experiment without new evidence.
