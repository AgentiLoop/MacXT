# MacXT, the Mac friendly NeXT emulator

<img width="1986" height="1201" alt="OPENSTEP 4.2 on a NeXTstation Turbo Color in MacXT, browsing the web with WebBrowser from the MacXT Tools disk" src="https://macxt.xcf.ai/screenshot.jpg" />

MacXT is a native macOS emulator of NeXT computers. It runs **NeXTSTEP 3.3** and
**OPENSTEP 4.2** on a NeXTcube, a NeXTstation Color or either Turbo model, with a 68040 or a
68060 and, on the NeXTcube, a NeXTdimension board. The machine uses the Mac's keyboard,
mouse and trackpad, plays and records sound through the Mac, is on a network through the
Mac, shares a folder and a clipboard with it, and prints to its printers.

- **Download:** [macxt.xcf.ai/download](https://macxt.xcf.ai/download), a Developer ID signed
  and notarized Universal app for Apple silicon and Intel, macOS 14 or later.
- **User guide:** [macxt.xcf.ai/guide](https://macxt.xcf.ai/guide) starts from nothing: what
  you need, starting a machine, installing each system, and the menus.
- **Website:** [macxt.xcf.ai](https://macxt.xcf.ai).

MacXT ships no NeXT ROM and no operating system: you supply your own.

### Source

MacXT is closed source. Its three processor cores are open, each a separate Swift package
by Todd Bruss under the MIT License:

| Package | What it emulates |
|---|---|
| [M68K](https://github.com/AgentiLoop/M68K) | Motorola 68040 and 68060, the machine's processor |
| [DSP56003](https://github.com/AgentiLoop/DSP56003) | The machine's DSP (a DSP56001, emulated in the package's DSP56001 mode) |
| [i860Xp](https://github.com/AgentiLoop/i860Xp) | Intel i860 XP, the NeXTdimension board's processor |

The [MacXTDimension](https://github.com/AgentiLoop/MacXTDimension) graphics-board package
is also public under the MIT License. MacXT uses it from the sibling checkout
`../MacXTDimension`; its `NeXTdimension` library is shared by MacXTMachine, MacXTPlus,
and MacXTCore.

### Supported systems

- **NeXTSTEP 3.3.** Installs from its CD image and boot floppy disk.
- **OPENSTEP 4.2.** **Disk > Create Bootable OPENSTEP CD Copy…** makes a copy of the
  OPENSTEP 4.2 User CD image that boots on the 68k machines. Your image is not changed.

The [user guide](https://macxt.xcf.ai/guide#nextstep) has the steps for both.

### What it does

- **Machines.** NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color.
  The non-turbo machines use the Rev 2.5 v66 ROM, the turbo machines a Rev 3.x ROM (v74
  was tested).
- **Processors.** A 68040, or a 68060 at 50 MHz (66 MHz on the Turbo models). On Apple
  silicon, **Boot > Compiled 68040 Code (JIT)** runs the processor's integer instructions
  as compiled code.
- **Color.** 12-bit color on the color stations, and 24-bit color on a NeXTcube with a
  NeXTdimension board (you need the board's ROM image).
- **Larger screens** on all four machines and on the NeXTdimension: 1920 × 1080,
  1920 × 1088, 1680 × 1280 and 2048 × 1280, next to the standard 1120 × 832.
- **Disks.** A hard disk image, a CD-ROM drive and a floppy disk drive; discs and floppy
  disks can be changed while the machine runs. A data CD in an Apple SuperDrive can be
  read directly. Macintosh (plain HFS) floppy disks and CDs mount in NeXTSTEP.
- **Optical disks.** The NeXTcube (not the Turbo) can have its 256 MB optical disk drive.
- **SSD startup** (experimental). **Disk > Convert HD to SSD…** makes one `ssd.img` from a
  hard disk image; NeXTSTEP then reads and writes its files without SCSI in between. Keep
  backups, and shut down inside the guest before quitting.
- **Sound.** What NeXTSTEP plays is heard on the Mac; NeXT programs record from the Mac's
  microphone, which is open only while they do.
- **Network.** A private network whose gateway is the Mac, with nothing to set up, at
  10 Mb, 100 Mb, 1 Gb or 2.5 Gb. **Machine > Forwarded Ports** lets the Mac log in to the
  NeXT with telnet and copy files with FTP. **Machine > Network Connection** can put the
  Ethernet on one of the Mac's interfaces instead.
- **A shared folder.** A folder of the Mac, chosen in **Machine > Shared Folder**, that
  NeXTSTEP finds by itself as `/Net/mac/Shared`.
- **One clipboard.** With SharedClipboard.app from the MacXT Tools disk turned on, text,
  styled text and pictures copy and paste both ways.
- **Printing.** NeXTSTEP finds a printer called "Mac" by itself; **Machine > Print To**
  sends its pages to one of the Mac's printers or to files in a folder.
- **Pointer and scrolling.** The NeXT pointer follows the Mac's. The wheel, or two fingers
  on a trackpad, scroll what is under the pointer, though NeXTSTEP knows no wheel.
- **Switching off.** Quit MacXT or close its window while NeXTSTEP runs, and MacXT offers
  to have it shut itself down first.
- **The MacXT Tools disk** (**Disk > Insert MacXT Tools Disk**), with programs for NeXTSTEP:
  - **WebBrowser**, whose pages WebKit renders on the Mac. With Live Page on, the Mac
    shows the page itself in the NeXT window.
  - **System Info**, which shows what the running machine has.
  - **Window Shade**, which rolls windows up into their title bars.
  - **Shared Clipboard**.
- **Machines to pick, and a memory.** The toolbar lists ready-made machines and the ones
  you save under a name with their disks and settings.
- **A command line.** Most of what the menus set, options set too, and a machine can run
  without a window. See [the guide](https://macxt.xcf.ai/guide#cli).

Not there yet: a graphics tablet, a debugger, network boot and HFS+ discs. On the
NeXTdimension the video input and output chips and the JPEG path are not modelled; its
color display works.

<img width="1976" height="1207" alt="Window Shade in OPENSTEP 4.2: a window rolled up into its title bar, with the NeXT Dock along the right edge" src="https://macxt.xcf.ai/screenshot-window-shade.png" />

### Sister projects

[Sid64](https://sid64.xcf.ai) (Commodore 64 and 128), [MacMiga](https://macmiga.xcf.ai)
(Amiga 500) and [Macxine](https://macxine.xcf.ai) (Macintosh Classic, Classic II and
Quadra 700).

### Credits

MacXT by Todd Bruss. The [M68K](https://github.com/AgentiLoop/M68K),
[DSP56003](https://github.com/AgentiLoop/DSP56003) and
[i860Xp](https://github.com/AgentiLoop/i860Xp) Swift packages are by Todd Bruss.

### License

Copyright (c) 2026 AgentiLoop.ai, a Logos InkPen LLC company. All rights reserved.

MacXT is proprietary software distributed under the MacXT Software License Agreement:
you may install and use it, in executable form, for your own personal or internal
business use. You may not redistribute, resell, reverse engineer, or create derivative
works of it. It is provided "as is", without warranty of any kind. The agreement comes
with the app; see [LICENSE](LICENSE) for the full text.

The M68K, DSP56003 and i860Xp processor packages are separate Swift packages, each
distributed under the MIT License.

MacXT is not affiliated with or endorsed by Apple, NeXT, Motorola or Intel. Hardware names
identify the systems being emulated.

---

Created using [AgentiLoop.ai](https://agentiloop.ai).
