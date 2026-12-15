# TMC inline register bank

## Design (cycle 37)

`Sources/NeXTTurboMemoryController/TMC.swift:7–9` decodes a byte address by
clearing its two low bits and looking up the resulting word address, replacing
an ordered search through four register ranges. The complete UInt32 address is
retained, so high addresses do not alias low registers.

Lines53–54 replace the four-element heap array with inline `SIMD4<UInt32>`
storage. Register-bank copies no longer share an array allocation or require
copy-on-write detachment. This uses SIMD as fixed storage, not as a claim of
vectorized register operations. Reset values, big-endian byte access, parity
masking, display-size overrides and interrupt behavior remain unchanged.

## Regression coverage

`Tests/NeXTTurboMemoryControllerTests/RegisterBankTests.swift:9–39` checks all
65,536 offsets before and after writes for all four station/color combinations,
using independent expected bytes, plus four out-of-page/high offsets.
Lines41–66 check all 256 byte values at each writable word byte, untouched bytes,
copied state, display overrides and reset. Existing `TMCTests.swift:8–49` covers
identity, address routing, NMI, retrace and interrupt acknowledgement.

The initial new page test incorrectly expected NMI to remain asserted although
its generated write to offset35 was even; corrected before the baseline commit.
No production behavior was changed to satisfy that mistaken expectation.

## Measurement

From the repository root:

```
MACXT_TMC_BANK_BENCHMARK=1 swift test --package-path Packages/MacXTBoard -c release --filter tmcRegisterBankBenchmark
```

`RegisterBankTests.swift:68–107` runs 32,768 rounds of twelve register-byte
write/read pairs and one unmapped read per sample. It measures with and without
a retained controller snapshot after each round. Each mode has one warm-up and
seven measured samples. Controller setup, snapshot capacity reservation, final
checks and destruction are excluded; register operations, checksum accumulation
and snapshot appending are included. All retained writable bytes are verified;
checksum is 50,069,504 in both modes.

| Retained snapshots | Original median ms | Candidate ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| No | 1.466542 | 1.284417 | 1.107958 |
| Yes | 2.120917 | 1.170708 | 1.191625 |

These synthetic register workloads were run separately from suites, but not
isolated from all host activity. The two changes were measured together; their
individual contributions are not established. Inline storage increases the
controller's inline footprint; process memory and whole-machine copy costs were
not measured. No guest throughput, boot, CPU/power or whole-emulator gain is
claimed. Do not repeat this experiment without new evidence.

Board Debug/Release suites, the separately enabled benchmark, all397 reported
root Release tests, the Release MacXT product build and both Swift source
analyses passed. Commits: `1de9417` tests/baseline; `9f33741` implementation.
Logs: `/tmp/macxt-c37-*.log`. Guest disks and the running emulator were not changed.
