# MacXTPlus

MacXT's own additions to the machine, kept apart from the machine (MacXTMachine), the app
(MacXTCore) and the device packages. One Swift package with one target and one library product per
module; each module has its own folder with `Sources/`, `Tests/`, a `CLEANROOM_SPEC.md`,
`NOTICE.md`, `LICENSE` and `PROVENANCE.json`. Almost nothing here comes from a
manufacturer's manual, so each module's specification is its documentation: it says what
the module does, names the few outside documents it rests on (Intel's i860 manual for
`N11Clock`, Apple's `bpf(4)` for `LANBridge`, the clock chip and NeXT's file formats where
they are used) and marks MacXT's own choices `[compat]`. Every source file's first lines
name its specification section.

| Module | What it is | Used in (MacXTMachine: `NeXTBus`, `NeXTMachine`; MacXTCore: the rest) |
| --- | --- | --- |
| `PostScriptPrinting` | the printer "Mac" that NeXTSTEP finds by itself on its network (LPD on 515, raw on 9100); jobs go to one of the Mac's printers or into a folder (moved from MacXTServices) | `EmulatorSession.build` |
| `GuestBrowserHost` | Mac side of the guest's WebBrowser: WebKit off-screen or, with Live Page, in the view that shows the guest's screen, gateway port 3333 (moved from MacXTServices) | `EmulatorSession.build`, `MacXTApp` |
| `SharedClipboard` | one clipboard for the Mac and the guest, whose `Guest/SharedClipboard` program keeps a connection to port 3336 | `EmulatorSession.build`, `GuestView` |
| `SharedFolder` | a folder of the Mac's that NeXTSTEP finds by itself as /Net/mac/Shared (NFS version 2 and its mount protocol, over the gateway's RPC) | `EmulatorSession.build`, `Windowless` |
| `SystemInfoHost` | System Info's gateway services: the report on port 3334, COPY/TIME on 3335. They send text; MacXTCore's `SystemInfoReport` builds it from the machine | `EmulatorSession.build` |
| `GuestPatches` | Patches to what the guest loads: `HDScreen` (1920 × 1080: ROM display description with CRC fix, early-globals move, kernel video-memory patches), `StringTableFix` (OPENSTEP 4.2's graphical boot panel), `PVKernel` and `SSDKernelPatch` (the PV SSD's disk strategy in the bootstrap's kernel, or in a loaded kernel), `BoardClock` (the 50 or 66 MHz MacXT runs, reported by the kernel in place of the real board's 25 or 33) | `NeXTBus` (LargerScreen.swift, BoardClock.swift, disk reads), `SSDConverter`, `SSDKernelPatch.swift` |
| `PVBlock` | `PVBlockDevice`: the PV disk, a disk image the guest reads and writes through registers at $40000000 with no SCSI in between (MacXT PV block ABI 1, defined in its `CLEANROOM_SPEC.md`; guest drivers in `Guest/PVBlock`). `transformRead` lets the machine apply its guest patches to what is read | `NeXTBus`, `EmulatorSession.build` (`--pv-disk`, SSD startup), `Windowless` |
| `N11Clock` | XP clock labels; NeXTdimension setup lives in Core's `N11ClockIntegration.swift` | `EmulatorSession.build`, `Windowless`, the i860 menus |
| `StartupDisk` | The startup disk: HD, SSD (PV root, its own startup disk), CD-ROM image or floppy. Sets the ROM's boot drive in NVRAM (`sd`/`fd`) and the SCSI IDs; `BootCommand` checks a whole boot command with kernel arguments (`sd -s`, at most 11 characters: NVRAM bytes 18-29); `SSDPair` checks an SSD and its bootstrap | `EmulatorSession`, `Windowless`, the Startup menu |

| `NVStore` | The clock chip's 32 NVRAM bytes kept in a file between runs (boot command, verbose switch, everything the ROM's `p` command sets) | `EmulatorSession` (Machine > NVRAM File, `--nvram`), `Windowless` |
| `LANBridge` | `BPFLink`: the Ethernet bridged onto a Mac interface through `/dev/bpf*`, with the ROM's Ethernet address; group frames and the guest's own pass the kernel filter | `EmulatorSession` (Machine > Network Connection, `--bridge`), `Windowless` |

### NVRAM file

Saved when the machine is switched off (Start of another machine, closing), when the guest
powers down, and when MacXT quits; loaded at Start. A kept NVRAM wins over the defaults,
except that the Boot menu still sets verbose or graphical and a Floppy or CD-ROM startup
still sets the boot drive. Checked headless with the Rev 2.5 v66 ROM: at `NeXT>` the
ROM's `p` command changed the boot command to `fd`; the file then held `fd` with the ROM's
checksum, and the next run with the same file printed `Boot command: fd` and booted
`fd(0,0,0)`. Without the file the same run boots `sd`.

### Bridged Ethernet

`/dev/bpf*` belongs to root: give your user read and write access to it (Wireshark's
ChmodBPF does) or bridging fails at Start with a message saying so. While bridged the
gateway services (WebBrowser, System Info, printing) are not there. Wi-Fi access points
normally drop frames from an address that has not joined them, so bridge a wired
interface. Checked as root on this Mac's Wi-Fi (`en1`, the only active interface): 30
ARP frames went out and 9 broadcast frames came in through the filter, but the router's
unicast reply did not arrive, as expected on Wi-Fi. On a pair of the Mac's virtual interfaces (`feth`), frames of all lengths went both
ways unchanged. A wired LAN and a guest boot on a
bridged link have not been tried: no wired link was up. The opt-in check is
`MACXT_BRIDGE_IF=en0 MACXT_BRIDGE_ROUTER=192.168.1.1 MACXT_BRIDGE_ADDRESS=0.0.0.0 swift test --filter bridgedARP`
(needs `/dev/bpf*` access).

### Showing a picture once it is drawn

BeigeBox's FrameHold idea was already in MacXT: the Emulator's Drawing rule publishes a
picture after 10,000 instructions with no video-memory write, or after 1 guest second of
continuous drawing and then every 0.1 s. `Tests/MacXTTests/ZZDrawingRuleTests.swift`
watches one headless boot (v66 ROM, NeXTcube) under both a fixed 60 Hz picture and that
rule:

| Boot | Rule | Pictures shown | Taken during a drawing | Half drawn |
| --- | --- | ---: | ---: | ---: |
| NeXTSTEP 3.3, 100 s | 60 Hz | 247 | 55 | 42 |
| | Drawing rule | 222 | 0 | 0 |
| OPENSTEP 4.2, 120 s | 60 Hz | 191 | 77 | 61 |
| | Drawing rule | 157 | 0 | 0 |

So nothing new was needed; the rule is kept as it is.

Verbose or graphical boot stays where it is stored, in the NVRAM of the clock chip
(`RTCSerial.verboseBoot`, MacXTChips); `RTCSerial.bootDrive` sits next to it.

Package dependencies: none. MacXTCore owns network-service conformances and registration,
shared-folder RPC translation, the Ethernet attachment conformance and NeXTdimension setup.
The local frame queue and XDR codec retain their source attribution in `THIRD_PARTY_NOTICES.md`.
Used by MacXTMachine (GuestPatches, PVBlock) and by MacXTCore (every module); the app's
tests reach the modules through those two.

## Tests

`swift test` in this folder runs every module's tests; `swift test --filter <Module>Tests`
runs one module's. The root tests (`Tests/MacXTTests`) still cover these through MacXTMachine and MacXTCore:
ScreenSize, StringTableFix, SSDKernelPatch, SSDConverter, SystemInfo, StartupDiskSession,
SolidStateDisk, PVBlock (the registers on the bus and the guest patches on PV reads) and the
i860 boot matrix.
