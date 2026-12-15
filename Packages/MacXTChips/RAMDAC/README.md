# Bt463 register storage

## Compact address mapping — cycle 34

`Sources/Bt463RAMDAC/Bt463.swift:4–29,58–61,99–121` decodes writable register
addresses into 32 compact storage slots carried by the decoded cell. Previously,
register words were indexed by the hardware address in a 784-element array.
The twelve narrow registers, four wide registers and sixteen window entries now
share a 32-element array. Identity and unmapped addresses have no backing slot.
Palette storage, address progression, byte phases and window latch behavior are
unchanged. Copy-on-write value semantics remain; no unsafe storage was introduced.

The register element payload falls from 3,136 to 128 bytes, a reduction of 3,008
bytes per independently allocated register array. These are calculated element
sizes, not allocator or process-memory measurements. Palette storage is separate
and unchanged; copied chips initially share both arrays.

`Tests/Bt463RAMDACTests/StorageTests.swift:17–69` checks all 4,096 internal
addresses, every writable register's independently patterned bytes, identity and
unmapped writes, address advancement, independent copied-register mutation and
copies taken after one/two bytes of a window transaction. Existing tests also
cover palette boundaries, address wrap, phase restart and interrupted window writes.
This is regression coverage of the existing interface, not new hardware validation.

Run from `Packages/MacXTChips`:

```
MACXT_RAMDAC_STORAGE_BENCHMARK=1 swift test -c release --filter bt463StorageBenchmark
```

`StorageTests.swift:71–109` writes 8,192 entries per sample, cycling across all
32 writable registers, with and without retaining a chip copy after each entry.
One warm-up precedes seven measured samples. Construction, snapshot-array
reservation, final byte verification and destruction are outside the timer;
address selection, register writes and optional snapshot retention are inside.
All saved entries and the final chip contents are verified after timing. Runs
were separate from suites, not isolated from all host activity.

| Retain each chip | Original median ms | Compact median ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| No | 0.104167 | 0.101583 | 0.102042 |
| Yes | 0.919792 | 0.267208 | 0.277125 |

The retained-copy case deliberately stresses copy-on-write. No meaningful speedup
is claimed for unique-chip writes; no guest display speed, whole-machine snapshot,
CPU, power or process-memory improvement has been measured. Baseline retained-copy
samples varied from 0.862 to 2.682 ms; the full samples remain in the logs.

Validation passed: Chips Debug/Release suites, separately enabled benchmark,
all 397 reported root Release tests, Release MacXT product build, and analysis
of both changed Swift files. Commits: `4b541cc` tests/baseline, `1b4964a`
implementation. Logs: `/tmp/macxt-c34-*.log`. Guest disks and the running emulator
were not used. Do not repeat this storage experiment without new evidence.
