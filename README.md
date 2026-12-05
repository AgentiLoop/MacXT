# MacXT, the Mac friendly NeXT emulator

<img width="1986" height="1201" alt="image" src="https://github.com/user-attachments/assets/bf96749d-34d0-498e-9c05-b56f486ab263" />

Native macOS NeXT emulator under construction. **MacXT now officially supports NeXTSTEP
3.3 and OPENSTEP 4.2**, and has a user patch for OPENSTEP 4.2 so that it boots on the 68k
machines. The machine runs at full speed with the Mac's keyboard and mouse, plays its
sound, has a CD-ROM drive and a floppy disk drive whose disks can be changed while it
runs, is on a network through the Mac, and comes with a web browser for NeXTSTEP whose
pages WebKit renders on the Mac. **Still open:** a blank hard disk needs a boot command
typed at the ROM monitor, and there is no sound input.

New to MacXT? The [user guide](USERGUIDE.md) starts from nothing: what you need, starting
a machine, installing each system, and the menus.

Website: [macxt.xcf.ai](https://macxt.xcf.ai). Sister projects:
[Sid64](https://sid64.xcf.ai) (Commodore 64 and 128), [MacMiga](https://macmiga.xcf.ai)
(Amiga 500) and [Macxine](https://macxine.xcf.ai) (Macintosh Classic, Classic II and
Quadra 700).

### Get MacXT

- **The app.** Download the signed and notarized **MacXT.app** from
  [Releases](https://github.com/AgentiLoop/MacXT/releases/latest), or build it:
  `Bundle/make-app.sh` makes `.build/MacXT.app` (Universal, with its icon). Open it,
  choose a machine and disk images from the toolbar, and press Start.
- **The command line, from the app.** The executable inside the bundle takes the same
  options as a source build:
  `/Applications/MacXT.app/Contents/MacOS/MacXT --rom ROM --hd DISK`.
- **The command line alone.** `swift build -c release` makes `.build/release/MacXT`
  without a bundle.

[COMMAND_LINE.md](COMMAND_LINE.md) has each of the three step by step.

### Supported systems

- **NeXTSTEP 3.3.** Installs from its CD image and boot floppy disk.
- **OPENSTEP 4.2.** MacXT has a user patch for 68k booting: **Disk > Create Bootable
  OPENSTEP CD Copy…** makes a copy of the OPENSTEP 4.2 User CD image that boots on the
  68k machines. Your image is not changed.

The [user guide](USERGUIDE.md) has the steps for both.

### What works

- **Machines.** NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color.
  The non-turbo machines use the Rev 2.5 v66 ROM, the turbo machines a Rev 3.x ROM (v74
  was tested).
- **Color.** 12-bit color on the color stations, and 32-bit color on a NeXTcube with a
  NeXTdimension board.
- **A 1920 by 1080 screen** on all four machines and on the NeXTdimension board, under
  NeXTSTEP 3.3 and OPENSTEP 4.2.
- **Disks.** A hard disk image that is written in place, a CD-ROM drive and a floppy
  disk drive. Discs and floppy disks can be changed while the machine runs.
- **Sound.** What NeXTSTEP plays is heard on the Mac. The machine has its DSP56001,
  which NeXTSTEP uses to decompress sounds, and the ATC Sound Fix for the ones NeXT's
  own decoder leaves silent.
- **Network.** The machine is on a private network whose gateway is the Mac, with
  nothing to set up: NeXTSTEP 3.3 configures itself on it. Machine > Network Speed makes
  the Ethernet link 100 Mb, 1 Gb or 2.5 Gb instead of the 10 Mb of the real boards.
- **A web browser for NeXTSTEP** (`Guest/WebBrowser`), whose pages WebKit renders on
  the Mac. Disk > Insert MacXT Tools Disk puts it in the floppy disk drive. Written by
  Todd Bruss.
- **Clock.** The Workspace shows the Mac's date and time.
- **Machines to pick, and a memory.** The toolbar's first menu lists the machines ready
  made, and the ones you save under a name with their disks and settings. Each ROM file
  is chosen once. The window opens the way you left it and waits for Start.

Click the screen to give it the keyboard and capture the mouse; **Escape releases the
mouse**. Command keys go to NeXTSTEP except Command-Q, and Option is the NeXT Alternate
key.

How the ATC Sound Fix, the NeXTdimension board and the 1920 by 1080 screen came about
is told at length at the top of [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md).

### Build

Requires macOS 14 or later, Swift 6 and Metal.

```sh
swift build -c release    # .build/release/MacXT
swift test
Bundle/make-app.sh        # .build/MacXT.app
```

### More

- [USERGUIDE.md](USERGUIDE.md): the user guide. What you need, starting a machine,
  installing NeXTSTEP 3.3 and OPENSTEP 4.2, and the menus.
- [COMMAND_LINE.md](COMMAND_LINE.md): downloading the signed app, compiling on the
  command line and building the app; the options and the menus; and the steps to
  install NeXTSTEP 3.3 on a new hard disk image. No ROM, operating system or disk image
  is included.
- [DSP_EMULATION.md](DSP_EMULATION.md): the DSP56001 and the ATC Sound Fix, with what
  was measured.
- [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md): the stories of the ATC Sound Fix,
  the NeXTdimension board and the 1920 by 1080 screen; how each part works, what was
  measured and what is not done; the hardware reference; and the development log cycle
  by cycle.

### Credits

MacXT is created by Todd Bruss. Its code is based on reading Motorola's processor
manuals and NeXT's hardware manuals.

MacXT was inspired by, and owes a great deal to,
[Previous](http://previous.alternative-system.com), the NeXT emulator written by Andreas
Grabher, Simon Schubiger and Gilles Fétis.

Two parts of MacXT are ports of Previous's code to Swift, under its license:

- **The DSP56001** (`Sources/MacXT/DSP56001.swift`), from its `dsp_cpu.c` and
  `dsp_core.c`, which are the ARAnyM developer team's DSP emulation.
- **The Intel i860** of the NeXTdimension board, the
  [I860](https://github.com/AgentiLoop/I860) package, from its i860 core, which is Jason
  Eckhardt's i860 emulator with changes by Simon Schubiger and Andreas Grabher.

The **ATC Sound Fix** (`Sources/MacXT/ATCFrameCounts.swift`) is by Todd Bruss. It is not
part of the DSP port and has no code of Previous in it: it was written from NeXT's own
decoder source (SoundKit, in Apple's Darwin 0.1 release) and from the sound data as
MacXT's DMA carries it to the DSP.

The rest is MacXT's own code; a comparison of the two sources found no lines of
Previous in it. Where the NeXT manuals left gaps in how the hardware behaves, the
source of Previous was our reference, in parts of: the memory map and the board's
registers, the clock chip, the keyboard, mouse and sound interface, the serial and
printer ports, SCSI and its DMA, the floppy and optical drives, Ethernet, the turbo
boards' controllers and the NeXTdimension board's memory and devices. Without
that work MacXT would not exist in this form. [NOTICE](NOTICE) lists it file by file.

### License

Copyright (C) 2026 AgentiLoop.ai, a Logos InkPen LLC company.

MacXT is free software: you can redistribute it and/or modify it under the terms of the
GNU General Public License as published by the Free Software Foundation, either
version 2 of the License, or (at your option) any later version. It is distributed in
the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied
warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE)
for the full text.

The CPU cores are two separate Swift packages, fetched by Swift Package Manager:

- [M68K](https://github.com/AgentiLoop/M68K): the Motorola 68000, 68020, 68030 and
  68040 (MIT) by Todd Bruss.
- [I860](https://github.com/AgentiLoop/I860): the Intel i860 XR of the NeXTdimension
  board (GPL version 2 or later).

---

Inspired by [Previous](http://previous.alternative-system.com). Created using [AgentiLoop.ai](https://agentiloop.ai).
