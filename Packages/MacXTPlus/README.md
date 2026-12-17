# MacXTPlus

What MacXT has that Previous does not, kept apart from the emulation core (MacXTCore) and
the device packages. One Swift package with one target and one library product per
module; each module has its own folder with `Sources/` and `Tests/`.

| Module | What it is | Used by MacXTCore in |
| --- | --- | --- |
| `PostScriptPrinting` | LPD (515) and JetDirect (9100) print services on the guest's network that pass PostScript to a Mac print queue (moved from MacXTServices) | `EmulatorSession.build` |
| `GuestBrowserHost` | Mac side of the guest's WebBrowser: off-screen WebKit, gateway port 3333 (moved from MacXTServices) | `EmulatorSession.build`, `MacXTApp` |
| `SystemInfoHost` | System Info's gateway services: the report on port 3334, COPY/TIME on 3335. They send text; MacXTCore's `SystemInfoReport` builds it from the machine | `EmulatorSession.build` |
| `GuestPatches` | Patches to what the guest loads: `HDScreen` (1920 × 1080: ROM display description with CRC fix, early-globals move, kernel video-memory patches), `StringTableFix` (OPENSTEP 4.2's graphical boot panel), `PVKernel` and `SSDKernelPatch` (the PV SSD's disk strategy in the bootstrap's kernel, or in a loaded kernel) | `NeXTBus` (ScreenSize.swift, disk reads), `SSDConverter`, `SSDKernelPatch.swift` |
| `N10Clock` | The NeXTdimension's i860 clock: XR (N10) 50 MHz, XP (N11) 66 MHz, the board's instructions a microsecond | `EmulatorSession.build`, `Windowless`, the i860 menus |
| `StartupDisk` | The startup disk: HD, SSD (PV root via its patched bootstrap), CD-ROM image or floppy. Sets the ROM's boot drive in NVRAM (`sd`/`fd`) and the SCSI IDs; `SSDPair` checks an SSD and its bootstrap | `EmulatorSession`, `Windowless`, the Startup menu |

Verbose or graphical boot stays where it is stored, in the NVRAM of the clock chip
(`RTCSerial.verboseBoot`, MacXTChips); `RTCSerial.bootDrive` sits next to it.

Package dependencies: `MacXTServices` (UserModeNetwork), `MacXTDimension` (NeXTdimension)
and `../../../I860`. Used only by MacXTCore and the MacXT app's tests.

## Tests

`swift test` in this folder runs every module's tests; `swift test --filter <Module>Tests`
runs one module's. The root tests (`Tests/MacXTTests`) still cover these through MacXTCore:
ScreenSize, StringTableFix, SSDKernelPatch, SSDConverter, SystemInfo, StartupDiskSession,
SolidStateDisk and the i860 boot matrix.
