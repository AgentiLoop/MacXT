# MacXT vs Previous — feature audit (2026-12-12)

Reference: Previous (itomato mirror, commit 3c34677) at /tmp/prev-cmp/itomato, mainly
src/includes/configuration.h (every user-settable option) plus the source tree.
MacXT: working tree at 2bfb99c. Read-only audit: nothing was changed.

## Summary
For what MacXT targets (68040 NeXTcube / NeXTstation Color / both Turbos, plus the
NeXTdimension, running NeXTSTEP 3.3 and OPENSTEP 4.2) it covers the hardware these
systems need, and it adds a number of features Previous does not have. It lacks
most of Previous's breadth: 68030 machines, monochrome stations, memory configuration,
MO drives, more drives and SCSI devices, bridged networking/NFS, sound input,
tablet, debugger and recording.

## 1. Machines and CPU
| Feature | Previous | MacXT | Evidence (MacXT) |
|---|---|---|---|
| 68030 NeXT Computer / Cube030 | Yes (NEXT_CUBE030, nCpuLevel 3) | **No** — 68040 only | Processor.swift:17-20, 42; Tests/ZZTmp030Tests.swift rejects 68000/020/030 |
| NeXTcube 68040 | Yes | Yes | MachineTypes.swift:19 |
| NeXTstation (mono) / mono Turbo station | Yes | **No** (4 boards: cube, color station, cube Turbo, color Turbo) | MachineTypes.swift:19-22 |
| Color stations, Turbo boards | Yes | Yes | MachineTypes.swift:20-22 |
| CPU frequency / prefetch / compatible FPU / FPU type / MMU toggles | Yes (CNF_SYSTEM) | No; fixed 25/33 MHz budget | NeXTBus.swift (BusTiming baseCPUFrequencyMHz turbo ? 33 : 25) |
| Real-time pacing | bRealtime | Machine > Real Speed | Emulator.swift:44, 186 |
| CPU faster than the real board | — | **Super Charger 2×/4×** (MacXT-only) | MachineTypes.swift:8-12 |
| RAM size (4 banks) and RAM speed | Yes (CNF_MEMORY) | **No** — fixed 64 MB cube, 32 MB color, 128 MB Turbo | NeXTBus.swift:189 |
| NBIC / ADB toggles | Yes | No toggles; ADB on Turbo only | BoardRegisterIO.swift:80 |
| SCSI chip 53C90 / 53C90A | Selectable | Both in the package, picked by board | NCR53C90SCSI init(is53C90A:) |
| RTC MC68HC68T1 / MCCS1850 | Both | **MC68HC68T1 only** (no MCCS1850 found) | MC68HC68T1Clock/RTCSerial.swift:52 |
| DSP56001 | none / accurate / emu, memory expansion | Emulated (DSP package), external-memory switch | DSPBoard.swift:9-71 |
| Custom MAC address | bUseCustomMac | Not found | grep: no hits |
| Boot device / POT test options | ROM, SCSI, Ethernet, MO, floppy + tests | Not found as settings | grep: no hits |

## 2. NeXTdimension
| Feature | Previous | MacXT |
|---|---|---|
| Boards | Up to 3 (ND_MAX_BOARDS) with memory bank sizes and console slot | 1 board, fixed |
| i860 on its own thread | bI860Thread | Not found |
| i860 XP choice | — | **Yes** (`--i860 xp`, EmulatorSession.swift:250) |
| 1920×1080 board screen | — | **Yes** (MacXT-only) |

## 3. Storage
| Feature | Previous | MacXT | Evidence |
|---|---|---|---|
| SCSI devices | 7 targets: HD, CD or floppy each, write protection | HD at ID 0 + one CD-ROM at the next ID | EmulatorSession.swift:434-437 |
| Magneto-optical | 2 MO drives | Not supported: optical support was removed; the controller's addresses read 0 | BoardRegisterIO.swift (`opticalWindow`) |
| Floppy | Up to 4 drives (FLP_MAX_DRIVES) | 1 drive, hot-swap, 720K/1.44M/2.88M | EmulatorSession.swift (floppyDrive: true); COMMAND_LINE.md |
| Physical CD from the Mac (SuperDrive) | — | **Yes** | README, COMMAND_LINE.md |
| Bootable OPENSTEP 4.2 CD copy tool | — | **Yes** | README |
| Blank HD / floppy creation | Floppy (CreateFloppyController) | HD 16–2048 MiB and floppy | COMMAND_LINE.md |

## 4. Network
| Feature | Previous | MacXT |
|---|---|---|
| User-mode NAT | SLiRP (bootp, icmp, rip, ntp, tftp, rpc, nfs) | Own UserModeNetwork: ARP, ping, BOOTP/DHCP, RIP, NTP, DNS, NetInfo, portmapper, bootparams (UserNetwork.swift:21; NetInfo.swift:77-80) |
| pcap bridged networking | Yes (enet_pcap.c) | **No** (no pcap/bpf/vmnet) |
| Built-in NFS shares | Up to 4 (slirp/nfs) | **No** |
| TFTP / network boot | Yes (tftp.c, BOOT_ETHERNET) | No |
| Inbound connections | Not checked | **Not done** (DEVELOPMENT_DETAILS.md:521) |
| Link speed 100M/1G/2.5G | — | **Yes** (MacXT-only) |
| Twisted pair option | Yes | Not found |

## 5. Sound, printing, input, display
| Feature | Previous | MacXT |
|---|---|---|
| Sound output | Yes | Yes (AVAudioEngine) |
| Sound input / microphone | Yes (bEnableMicrophone, 8012 Hz codec, snd.c:336) | **No** (README.md:15) |
| ATC Sound Fix | — | **Yes** (MacXT-only) |
| Laser printer | Prints pages to PNG/TIFF, paper A4/Letter/B5/Legal | Printer interface emulated; printing goes through PostScript LPD (515) / JetDirect (9100) to the Mac's CUPS (PostScriptPrinting.swift:1-2); no PNG/TIFF page output |
| Tablet | 7 tablet models | **No** |
| Keymap options / swap Cmd-Alt | Yes | Not found (fixed Mac layout; Option = Alternate) |
| Mouse scaling / autograb | Yes | No scaling settings found; click to capture, Esc releases |
| Screen modes | Single / all / group, up to 4 monitors, fullscreen, statusbar, titlebar | One screen shown (Show Display chooses MegaPixel or ND), window 50–200 %, macOS full screen |
| 1920×1080 guest screen | — | **Yes**, all four boards + ND (MacXT-only) |
| Screenshot | Shortcut | Windowless only (`--screenshot`, Windowless.swift:81) |
| AVI recording | Yes (avi_record.c) | No |

## 6. Tooling and UX
| Feature | Previous | MacXT |
|---|---|---|
| Debugger / disassembler / profiler (m68k, DSP, i860) | Yes (src/debug) | **No**; Debug > Log Status only |
| Save states | Not found in config | No |
| Front ends | SDL GUI, macOS, Windows | Native SwiftUI + Metal macOS app, signed/notarized Universal |
| Saved named machines | Config files | My Machines menu, remembered setup |
| Headless scripted runs | — | `--windowless --script ...` |
| Guest apps | — | WebBrowser (WebKit on the Mac) and System Info on the MacXT Tools disk |

## 7. Size
- MacXT: about 28,200 lines of Swift (app 5,936 + packages 9,043 + M68K 7,272 + I860 3,608 + DSP 2,376); 123 `@Test` declarations in Tests/.
- Previous: about 197,000 lines in src/*.c, *.cpp, cpu/, dimension/, dsp/, slirp/.

## Not checked in this audit
Accuracy and timing compared side by side, Previous's GUI behavior, save-state support in Previous, and whether every Previous option actually works.
