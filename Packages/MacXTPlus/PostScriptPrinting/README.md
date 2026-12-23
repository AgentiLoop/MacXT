# Printing from NeXTSTEP

NeXTSTEP and OPENSTEP find a printer called **Mac** by themselves when MacXT's network is on: choose
Print in any program. Nothing has to be set up in the guest; if it has other printers, choose "Mac" in
the print panel. `lpr -PMac FILE` prints a PostScript file and `lpq -PMac` says what became of it.
In the first minute after a start NeXTSTEP's printer daemon is not ready yet.

**Machine > Print To** says where it goes, at once and for the next job:

- one of the Mac's printers. A PostScript printer gets the document as it is; any other needs PDF.
- files in a folder: `Documents/NeXT Prints`, or one you choose. They are PDF, or PostScript (`.ps`).

PDF needs [Ghostscript](https://www.ghostscript.com) (`brew install ghostscript`), because macOS can no
longer read PostScript. Without it files are `.ps`, and printers without PostScript cannot be chosen.

If nothing was chosen and the Mac has a printer called `HP_Color_Laser_PS`, that is used, as in
earlier versions. On the command line: `--printer QUEUE` or `--print-folder FOLDER`.

A job is "printed" for NeXTSTEP when the Mac's print queue or the folder has it. If it could not be
done, the right end of MacXT's toolbar says why, and so does `lpq -PMac`.

A printer set up by hand for an earlier version goes on working: remote host `10.7.4.1` (or `mac`),
queue `lp`, `ps` or `HP_Color_Laser_PS`, or port 9100.

`CLEANROOM_SPEC.md` has the rules, the limits and what was tried.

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
MACXT_LPD_LINE_BENCHMARK=1 swift test --package-path Packages/MacXTPlus -c release --filter lineScanningBenchmark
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
