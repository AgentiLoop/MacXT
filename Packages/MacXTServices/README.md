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

See `../README.md` for how the packages fit together and how to move a module.
