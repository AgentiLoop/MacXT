# MacXTServices

Mac-side network services on the guest's private network.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTServices | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `UserModeNetwork` | `UserModeNetwork/` | Unprivileged user-space NAT network for the emulated Ethernet | — | `MB8795Ethernet` (MacXTChips) |
| `GuestBrowserHost` | `GuestBrowserHost/` | Mac side of the guest's WebBrowser (off-screen WebKit) | `UserModeNetwork` | — |
| `PostScriptPrinting` | `PostScriptPrinting/` | LPD/JetDirect print services that pass PostScript to a Mac queue | `UserModeNetwork` | — |

Package dependencies: `MacXTChips`.

Used by other packages: only the MacXT app. The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_WEB_BENCHMARK=1 MACXT_NET_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| Internet checksum, 100,000 × 1,500 bytes | 4.68 s | 4.7 ms | 16-bit words from memory into a 64-bit sum, carries folded once |
| Web page conversion, 4 × 1120 × 832, true colour / 256 colours | 8.5 / 9.2 ms | 2.4 / 7.4 ms | One loop per depth over raw pointers |
| Web text sharpening, 4 pages | 114 ms | 39 ms | Separable 3×3 minimum and maximum |
| Run-length coding, 4 pages × 3 units | 126 ms | 52 ms | Units compared in place, one load each |
| Frame updates, 8 pages at 256 colours | 64 ms | 37 ms | Same run-length coder |

See `../README.md` for how the packages fit together and how to move a module.
