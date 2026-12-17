# PostScript printing to the host HP Color LaserJet

MacXT exposes an LPD receive-job service at **10.0.2.2:515** when the emulated
machine starts with networking enabled. It submits the original PostScript to
the local macOS queue **HP_Color_Laser_PS**, using `/usr/bin/lp -o raw`.
There is no PDF conversion, preview dependency, or Acrobat requirement.
This is a network printer, not emulation of the NeXT laser-printer hardware.

## Guest printer configuration

After opening the rebuilt MacXT app and starting the guest yourself, add a
remote Unix/LPD printer in the guest's printer administration utility:

| Setting | Value |
| --- | --- |
| Display name | HP Color LaserJet |
| Remote host | 10.0.2.2 |
| Remote queue | lp |
| Protocol / port | LPD / 515 |
| Printer description | A compatible color PostScript PPD |

The aliases `ps` and `HP_Color_Laser_PS` are also accepted as remote queues.
Do not choose the local NeXT laser-printer device or a monochrome description.
The bridge preserves color commands; it cannot recover color already removed
by a guest driver. Use a PPD appropriate for the HP's supported PostScript
features, fonts and paper sizes. No PPD is installed by this change.

The host queue must already exist, be enabled, and point to a PostScript-capable
printer. The bridge never changes the host default printer. Host printer options
that require filtering are not applied to the raw PostScript stream; page layout
and color selection belong in the guest-generated document.

## Completion and diagnostics

The bridge acknowledges the last received file only after the host `lp` command
exits successfully. This means **accepted by the host spooler**, not physically
printed. Use the macOS print queue to monitor or cancel accepted jobs. Guest
LPD status requests explain this; guest-side cancellation of host jobs is not
implemented. Host submission failures are returned as a nonzero LPD reply.
The `lp` job ID/errors inherit the app's stdout/stderr; bridge errors also use
NSLog. If a connection is lost or submission times out, inspect the host queue
before retrying: an accepted job with a lost acknowledgement may print twice.

## Deliberate limits

- One control file and one PostScript data file per connection, in either order.
- 32 MiB data, 64 KiB control, 1 KiB command lines, at most 99 copies.
- Four active receive jobs and four host submissions across sessions.
- A 120-second total receive deadline and 30-second host-submission deadline.
- Explicit PostScript (`o`) and BSD formatted/literal (`f`/`l`) print records;
  data must start with `%!`, optionally preceded by Control-D.
- Unknown-length/zero-length files, unsupported formats, mismatched references,
  duplicate files, invalid terminators and incomplete transfers are rejected.
- Guest filenames are identifiers only, never host paths. Temporary files are
  placed in a private directory and removed after submission. No shell is used.
- The service is inside MacXT's private guest network: it does not bind a host
  TCP port, require root, or expose an LPD server to the LAN.

The protocol subset follows RFC 1179 sections 5–7. It does not enforce reserved
client source ports because the service is private to the emulated guest.

## Verification

`swift test --filter PostScriptPrintingTests` exercises both file orders,
byte-at-a-time/coalesced delivery, every truncated prefix of a sample job,
rejection cases, copy counts, aborts, disconnects, concurrency limits,
injected host acceptance/failure and the raw host-command arguments. These
tests do not submit real print jobs. Guest driver/PPD compatibility and physical
HP output still require an end-to-end test after configuring the guest printer.

## LPD line-scanning experiment — cycle 44

The bounded bulk-scanning trial was **reverted**. Production parsing is unchanged.
It searched at most the remaining 1,024-byte line budget plus the delimiter,
appended a span at once and dispatched complete lines instead of switching phase
for every byte. Correctness checks passed, but the measured short-line regression
was not justified by any measured guest workload.

`Tests/PostScriptPrintingTests/LPDLineTests.swift:23–55` retains coverage of every
split of transfers containing 4-, 1,023- and 1,024-byte headers, empty fragments,
nonzero Data slice indices, exact replies and submitted document bytes. Overlong
headers are rejected before a newline, with exactly one close and no submission.
These tests extend the existing serialized suite to avoid competing with its
process-wide receive-token limit tests.

Lines 57–81 retain an opt-in benchmark:

```
MACXT_LPD_LINE_BENCHMARK=1 swift test --package-path Packages/MacXTServices -c release --filter lineScanningBenchmark
```

Each sample receives 256 two-byte data files, aborting each before submission.
The size field uses leading zeroes to create valid short or maximum-length headers.
One warm-up and seven measured samples use fresh services; input construction,
verification and close are outside timing. Synchronous receive, parsing, buffer
handling and reply capture are timed. Every sample checks all 769 acknowledgement
bytes, no submitted jobs and no close requests. No actual printer is contacted.

| Header bytes | Chunk bytes | Baseline ms | Trial ms | Restored ms |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 1460 | 0.121458 | 0.141750 | 0.124375 |
| 4 | 2564 (whole) | 0.120625 | 0.141542 | 0.122792 |
| 1024 | 1460 | 5.154500 | 3.866750 | 5.158792 |
| 1024 | 263684 (whole) | 5.124792 | 3.846375 | 5.122750 |

These medians are synthetic extremes, not representative guest throughput or
CPU/power measurements. The trial helped maximum-length lines but hurt short
ones. Do not repeat this approach without new workload evidence.

Services Debug/Release suites passed with the restored parser. The enabled
benchmark passed separately; all 397 reported root Release tests and the Release
MacXT build passed. The new test file passed Swift analysis. Logs:
`/tmp/macxt-c44-*.log`. Test commits: `e4a647b`, `31384d9`.
