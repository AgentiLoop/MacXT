# Swift packages with the MacXT prefix

## Current MacXTCore extraction

MacXTCore lives in private `AgentiLoop/MacXTCore` (local checkout `../MacXTCore`).
MacXT's root manifest pins its remote revision; no embedded Core package remains.
Authenticated access is required. All Core direct dependencies, including M68K and
i860Xp, use pinned GitHub revisions. The 24-file comparison with Previous and pre2
is recorded in that repository's `Documentation/COMPARISON.md`; integration results
and the historical review are in `PREVIOUS_COMPARISON_CORE.md` here.

The older extraction notes and counts below are historical snapshots. Their
local-path descriptions do not override the current manifests and lockfile.

## MacXTChips repository

MacXTChips now lives in `AgentiLoop/MacXTChips` on GitHub, with the local checkout at
`../MacXTChips`. Its eight library products and imports are unchanged. MacXTCore,
MacXTMachine, MacXTPlus, MacXTServices, MacXTBoard and MacXTDimension use that sibling
checkout rather than an embedded package. These remain local-path dependencies, not
GitHub URL dependencies.

MacXTChips depends on the standalone sibling `../MacXTHost` for EmulatorMedia;
no MacXT app checkout is required. Module licenses and technical limitations were retained;
named competing-emulator references were removed from the exported package.

The user authorized extraction after the comparison checkpoint. That changes the
repository location, not the unfinished audit's status. The comparison report remains
historical evidence; its `Packages/MacXTChips` paths refer to the pre-extraction tree.

## MacXTHost repository

MacXTHost lives in public `AgentiLoop/MacXTHost`, with the local checkout at
`../MacXTHost`. Its five products are EmulatorDisplay, EmulatorAudio, EmulatorMedia,
EmulatorMediaHost and GuestScreen. It requires Swift 6/macOS 14 and has no external
package dependencies (`../MacXTHost/Package.swift:9–19`).

MacXTCore and MacXTMachine use `../../../MacXTHost` from their package directories;
MacXTChips, MacXTDimension and MacXTBoard use the sibling `../MacXTHost`. The Board
availability gate checks that external manifest. No embedded package or fallback
remains. Build/test Host with `swift test --package-path ../MacXTHost` from MacXT.

The initial public commit is `f95149a862475b8bea1664fb6bafc3e6b42b4b70`.
Before publication all 66 tracked files and filenames passed the excluded-name
scan; four module licenses were preserved byte-for-byte. Standalone tests reported
76 tests, four optional skips. The current comparison and the tested FIFO/type
guard fix are recorded in `PREVIOUS_COMPARISON_HOST.md`; its original package paths
are historical. Module notices and technical qualifications remain intact.

## Historical counts

Counted on 2026-12-25 from the Swift files tracked by git. Lines include comments and blank lines.

| Package | What it does | Source files | Source lines | Test files | Test lines | Source files by name |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| **MacXT** | The app itself: a small launcher that calls MacXTCore | 3 | 154 | 112 | 17,146 | MacXTApp, MakeIcon, Package |
| **MacXTBoard** | NeXT's own board logic: DMA, keyboard/mouse/sound, timers, printer, optical controller, DSP wiring, cube and station boards | 27 | 3,283 | 23 | 3,329 | ADB, BoardFacts, ChannelState, CodecClock, ControlStatus, Converter, CubeBoard, DiskPass, DMA, DSPBoard, Hardclock, InterfaceChip, KMS, MemoryPort, MonitorCommand, MonitorWord, Optical, OpticalDrive, Package, Printer, Quadword, RAMBanks, SerialPorts, SoundBox, StationBoard, TMC, Transfers |
| **MacXTChips** | Standard, non-NeXT chips: clock, Ethernet, floppy, SCSI, serial, color palette, optical error correction | 32 | 3,333 | 22 | 3,244 | AddressMatch, Bt463, ByteQueue, Channel, ChipCommand, ClockFace, CodewordOfThirtySix, CommandBlock, Diskette, ESP, Ethernet, Floppy, FloppyCommand, FloppyDMA, FrameCheck, FrameLine, GaloisFieldOfBytes, ModeParameters, Nexus, NVRAM, OpticalBlockCode, Package, Results, RootClock, RTCSerial, SCC, SCSITarget, Sense, SerialTransfer, StatusPin, TimeSource, WireTime |
| **MacXTCore** | The Mac app around the machine: window, menus, display, setup, disk tools, windowless runner | 20 | 5,348 | 4 | 338 | DiskFirstAid, DisplayWatchdog, Emulator, EmulatorSession, GuestPace, MachineSetup, MacXTApp, MetalDisplay, NeXTScroller, Package, PictureWatch, ScrollHand, SessionDiskActions, SessionDisplayWatch, SoundRecording, SSDConverter, SwitchingOff, SystemInfo, Windowless, WindowlessDiagnostics |
| **MacXTDimension** | The NeXTdimension graphics board | 6 | 751 | 7 | 781 | BoardMemory, Dimension, DimensionExecution, DimensionScreen, DimensionSlot, Package |
| **MacXTHost** | Mac-side display, sound and disk images | 21 | 2,025 | 17 | 1,673 | AppleCDLayout, ATCFrameCounts, DeviceStore, DiskImageTools, DisplayWatchdog, FileStore, FrameGate, HFSVolume, HostDisc, HostDiscEject, LaidOutStore, Media, MetalDisplay, Microphone, Package, PictureMemory, SampleRing, ScreenSize, SoundBuffer, SoundPlayer, SoundSource |
| **MacXTMachine** | The emulated NeXT: processor on its bus, registers, device timing, run loop | 28 | 4,012 | 14 | 1,566 | BoardClock, BoardRegisterIO, BoardRegisters, BusAccess, BusHost, BusMemory, BusTime, BusTiming, DelayLoop, DeviceAccess, HostInput, HostRoutines, LargerScreen, MachineAccess, MachineTypes, MouseScaling, NeXTBus, NeXTMachine, Package, Processor, ProcessorName, RAMPages, RAMSnapshot, RegisterAccess, RunLoop, ShutdownWatch, SSDKernelPatch, WaitLoop |
| **MacXTPlus** | MacXT's own extras: web browser, printing, shared folder and clipboard, SSD, guest patches | 46 | 5,284 | 29 | 2,848 | BoardClock, BootCommand, BPFLink, ClipboardContents, ClipboardExchange, ClipboardRequest, FileProtocol, FileTree, GuestClipboard, GuestForms, GuestName, GuestPrinter, HDScreen, ImageFile, LineDaemonDialogue, N11Clock, NVStore, Package, PacketFilter, PagePane, PagePixels, PatternSieve, PDFMaker, PrintDestination, PrintJob, PrintServices, ProcessorName, PVBlockDevice, PVKernel, RunLength, SharedFolder, SSDKernelPatch, SSDStart, StartupDisk, StringTableFix, SystemInfoServices, WebBrowserService, WebBrowserSession, WebFrameEncoder, WebHostServer, WebPage, WebPage+Copy, WebPage+Delegates, WebPage+Input, WebPage+Scripts, WebPageScripts |
| **MacXTServices** | Network for the guest, without needing administrator rights | 17 | 2,173 | 12 | 1,004 | ForwardedPorts, Gateway, GatewayICMP, GatewayServices, GatewayUDP, GuestService, NetInfo, Outbox, Package, Reassembly, RemoteProcedures, StreamPeer, TCPFlow, UserNetwork, UserTCP, WireFormat, XDR |
| **MacXT2** | A separate NeXT emulator app, in its own repository (folder `MacXT_pre2`) | 61 | 12,357 | 41 | 5,095 | **MacXT2:** ClipboardExchange, DisplayView, EmulationSession, HostAudio, LaunchOptions, MacKeyMap, main, NeXTDataForms, PointerInput, PrintoutFolder, ProcessorPace, ScreenPicture, SelfTest, SettingsWindow<br>**MacXT2Headless:** main<br>**NeXTHardware:** DisplayFrame, DMAChannel, EthernetController, EventScheduler, FloppyDiskController, FloppyDiskImage, InterruptController, KeyboardLayout, KeyboardMouseInterface, LaserPrinter, MachineConfiguration, NeXTdimensionBoard, NeXTMachine, NeXTMotherboard, NeXTMotherboard+DeviceRegisters, NeXTMotherboard+DMA, NeXTMotherboard+NextBus, NeXTMotherboard+Printer, NeXTMotherboard+SerialPorts, NeXTMotherboard+SignalProcessor, NeXTMotherboard+Sound, NeXTMotherboard+Video, OpticalDiskController, OpticalDiskDrive, OpticalDiskImage, ParameterMemory, PrintedDocument, RealTimeClockChip, ROMConsoleTextReader, SCSIController, SCSITarget, SectorErrorCorrection, SerialCommunicationsController, SoundInterface, SystemControlRegisters, SystemTimer<br>**NeXTNetwork:** ClipboardProgram, ClipboardServer, DirectoryServer, FileServer, HostSocket, Packets, RelayedConnection, SerialPortListener, VirtualNetwork<br>**Manifest:** Package |
| **Total** | | **261** | **38,720** | **281** | **37,024** | |

All together: 10 packages, 542 Swift files, 75,744 lines.

- File names leave off `.swift` and cover source files only; test files are counted but not named.
- Each package's `Package.swift` counts as a source file.
- The MacXT row covers only the launcher and the main test suite. The eight packages inside MacXT have their own rows, so nothing is counted twice.
- `MacXT-dsp56003-validation`, an older checkout with the same nine packages, is left out.
