## Early alpha

# MacXT

Native macOS NeXT emulator under construction. The window app now boots NeXTSTEP 3.3
with a hard disk image and the installation image attached, at full speed, with the
Mac's keyboard and mouse. The graphical installation completes, and the installed disk
starts up to NeXTSTEP's first-run "Welcome" language and keyboard panel. The machine
plays its sound, has a CD-ROM drive and a floppy disk drive whose disks can be changed
while it runs, is on a network through the Mac, and comes with a web browser for NeXTSTEP
whose pages WebKit renders on the Mac. It has its DSP, and with the ATC Sound Fix
DarkForest's sounds play. **Still open:** a blank hard disk needs a boot command typed at
the ROM monitor, and there is no sound input.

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

[COMMAND_LINE.md](COMMAND_LINE.md) has each of the three step by step. Release 0.0.3 is
older than the DSP and the ATC Sound Fix; until the next release they are in a build
from source.

### What works

- **Machines.** NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color.
  The non-turbo machines use the Rev 2.5 v66 ROM, the turbo machines a Rev 3.x ROM (v74
  was tested).
- **Color.** 12-bit color on the color stations, and 32-bit color on a NeXTcube with a
  NeXTdimension board; the board has its own section below.
- **A 1920 by 1080 screen** on all four machines and on the NeXTdimension board, under
  NeXTSTEP 3.3 and OPENSTEP 4.2; how that came about is told below.
- **Disks.** A hard disk image that is written in place, a CD-ROM drive and a floppy
  disk drive. Discs and floppy disks can be changed while the machine runs.
- **Sound.** What NeXTSTEP plays is heard on the Mac. The machine has its DSP56001,
  which NeXTSTEP uses to decompress sounds, and the ATC Sound Fix (below) for the ones
  NeXT's own decoder leaves silent.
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

### The ATC Sound Fix

The ATC Sound Fix is by Todd Bruss. It is MacXT's own work.

DarkForest, one of NeXTSTEP 3.3's demos, was silent in MacXT. Its three sounds are
compressed in NeXT's ATC format, which the machine's DSP decompresses, and every frame
in them has a zero where its byte count belongs. The installation CD has the same
bytes. NeXT's DSP decoder takes a zero count for the end of the sound, so it played
nothing, and MacXT's DSP ran that decoder as it is written.

With the fix on, MacXT gives a frame whose count is zero a count as the sound is carried
to the DSP. The decoder only tests the count for zero and reads the frame by its other
fields, so the sound plays. The disk image and the machine's memory are not changed, a
sound whose counts are there passes through as it is, and so do the zeros that end
every sound. It is a compatibility filter and not a model of NeXT hardware, which is
why it has a switch.

- **Menu:** **Machine > ATC Sound Fix**. It is on unless you turn it off, it applies to
  the next machine started, and it is remembered with the machine.
- **Command line:** on as well; `--no-atc-fix` turns it off:

  ```sh
  MacXT --rom Rev_3.3_v74.BIN --hd hd.img --turbo --color --no-atc-fix
  ```

With it off the DSP gets the bytes as they are on the disk, and those sounds stay
silent.

So far it was checked in the test harness, which records the machine's sound output,
and not by ear. From an untouched copy of an installed disk, DarkForest's three sounds
came out as 968,052 samples with none clipped; without the fix, starting DarkForest had
given 17,780 samples that were all zero. A sound with proper counts (Grab's) gave the
same figures with the fix as without it. The fix handles mono sounds in the format
DarkForest uses. [DSP_EMULATION.md](DSP_EMULATION.md) has the figures and the limits.

### The NeXTdimension board

The NeXTdimension was NeXT's 32-bit color board for the cube: a NextBus card with its own
Intel i860 processor, its own memory and its own screen. MacXT has one. Put it in a
NeXTcube and NeXTSTEP 3.3 finds it in slot 2, loads NeXT's i860 kernel onto it and moves
the Workspace to the board's screen, in full color: 1013 distinct colors on the desktop,
where the 12-bit color station shows 602.

In the window, pick **NeXTcube with NeXTdimension** from the toolbar's machine menu; it
asks once for the board's 128 KiB EEPROM image. On the command line:

```sh
MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin
```

A cube with the board has two screens and MacXT has one window, so the window follows
whichever screen was drawn on last: the boot console on the MegaPixel Display first, then
the board's. Machine > Show Display pins it to one of them.

Getting there took two pieces. The processor is a Swift package of its own,
[I860](https://github.com/AgentiLoop/I860), an Intel i860 XR. Around it MacXT models the
board (`Sources/MacXT/Dimension.swift`): 32 MiB of main memory in two of its four banks,
4 MiB of video memory at 32 bits a pixel, the EEPROM with its flash commands, the memory
controller with its interrupts and retrace flags, the data path registers, the Bt463
RAMDAC and the board's NBIC registers. The 68040 reaches all that in slot space at
`$F2000000` and board space at `$20000000`, and the board interrupts it at level 5. We
had no NeXT hardware documentation to check this against. What we had was NeXT's own
software, and it is a strict judge: the board's ROM passes its self-test, and NeXTSTEP
reports "NeXTdimension Board in Slot 2: ROM Version 43, Memory Controller step 1, i860
step C.1, 32 Mbytes of DRAM installed" and then "NeXTdimension server running".

The bug that cost the most was a tidy-minded one. A floating-point load or store with
auto-increment has to update its base register before the access, even when the access
faults, because the trap handler in NeXT's kernel takes the fault address from that
register and undoes the increment itself. We had made the instruction restartable
instead, which looked more correct, and got "NeXTdimension Trap: Memory Access" and a
board that was reset over and over.

The two processors share one thread. The i860 gets 33 instructions for every microsecond
the 68040's instructions take, and catches up after 512 host instructions at most. Idle
loops on either side are passed over instead of executed, and while the i860 idles the
68040 runs on to the board's next retrace in one go. That, and keeping the board's
memory in two blocks that are addressed directly, took the test that boots to the
Workspace from 73 seconds to 53.

The board's screen can be 1920 x 1080 as well (Machine > Screen Size, or
`--screen 1920x1080` with `--dimension`); how is the last part of the next section. A
NeXTcube Turbo takes the board too.

Not modelled: video in and out, JPEG, video DMA, and more than one board. On the board's
screen the Workspace, the pointer and a dragged window were exercised; no application has
been run there yet. [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md) has the measurements
(cycles 57 and 63).

### How NeXTSTEP 3.3 got past NeXT's screen size

NeXT never shipped a display bigger than 1120 x 832, so getting NeXTSTEP 3.3 up to
1920 x 1080 in MacXT took some digging. The break came when we found that on the turbo
boards the kernel doesn't assume the screen size, it asks the hardware. The turbo memory
controller has two timing registers, `$02200088` and `$0220008C`, and the low 12 bits of
each hold the display counts: width in units of four pixels in the first, height in the
second. The mk-171.9 kernel reads them at `$04097EF6` for color and `$040975F0` for
monochrome, which we worked out from a memory dump. So MacXT simply answers 1920 x 1080
there.

That alone wasn't enough, because three other places still believed in the old size. The
ROM carries its own description of the display with the sizes built in (`km_coninfo`,
804 bytes into its globals), so MacXT changes that in the copy of the ROM it holds in
memory, never in the file on disk. Then the ROM's CRC-32 has to be brought up to date
(it's the long at offset 26, covering everything after the 30-byte header), otherwise
the ROM fails its very first test and just blinks the LED at you. Video memory had to
grow too, from 2 MiB to 8 MiB for color and from 256 KiB to 1 MiB for monochrome. And
the kernel itself has the extent of video memory hard-coded in two instructions (2 MiB
of color, 936 rows of monochrome), so with a bigger picture it faults and halts while
starting. MacXT finds those two instructions in RAM while the kernel is being loaded and
gives them the real extent.

With all of that in place, a NeXTstation Turbo Color with the Rev 3.3 v74 ROM draws the
ROM monitor and the kernel console on the wide screen, and NeXTSTEP comes up to the
Workspace with the desktop filling 1920 x 1080. The non-turbo machines, the NeXTcube and
the NeXTstation Color, are another matter: their kernel has 1120 x 832 built in and
never asks. They come last in this story.

The monochrome NeXTcube Turbo held out longer: on the big screen it died in the ROM
before it drew anything. Until it has sized main memory, that ROM keeps its stack and its
globals in the top 2 KiB of the board's 256 KiB of video memory. That is behind NeXT's
picture, but in the middle of ours, so the first thing the ROM did was clear the screen
and its own stack with it. MacXT moves that corner to the top of the bigger video
memory, in five instructions of its copy of the ROM. NeXTSTEP then came up with the
pointer in sixteen pieces across the screen, because on a monochrome board the kernel
draws the pointer itself, with 70 longs to a row built into the two functions that do
it. They get 120.

The NeXTdimension board was the next stop, and it went better than we feared. NeXT's
color board draws everything with its own i860 processor, running a small kernel that
the host loads onto it, and we expected 1120 x 832 to be buried all through that. It
isn't. The size comes from one place: the Window Server's driver for the board registers
the screen with two instructions, `PEA 832` and `PEA 1120`, and everything else takes it
from there, the i860 included. So MacXT hands that driver over with 1080 and 1920 in
those two instructions when NeXTSTEP reads it from the disk; the disk image itself is
not touched. The i860's kernel has just three numbers of its own built in: how much video
memory to map (4 MiB), how many bytes a row of the screen is (4608), and how many pixels
a row is where it draws the pointer (1152). They sit in five instructions, and MacXT
changes those in the board's memory at the moment the i860 starts the kernel. The board
itself gets 8 MiB of video memory instead of 4, in rows of 1920 pixels, and all four of
its memory banks filled (64 MiB). With that a NeXTcube shows the Workspace in 32-bit
color at 1920 x 1080 on the board's screen.

That left the two machines we had written off, the plain NeXTcube and the NeXTstation
Color. Nothing in their hardware says how big the screen is, so there is nothing for
MacXT to answer. But "the kernel has it built in" only means that the numbers are in
the kernel, and a kernel is something MacXT sees go by as it is loaded. The same
function that reads a turbo board's registers has a second branch for the other
boards, and that branch is all constants. For the cube: 1120 pixels shown, 1152 to a
row, 832 rows, 910 rows of video memory, and 72 longs to a row where the pointer is
drawn. For the color station: 2304 bytes to a row, 1120 of 1152 pixels, 832 rows, the
picture's size three times over, and the bytes after the picture, worked out from 78
rows with a shift and an add that we replaced by the plain number. MacXT writes this
screen's numbers over them while the kernel loads, as it already did for the turbo
boards' two. The Rev 2.5 ROM needed the cube's early stack moved out of the picture
just like the turbo ROM, in four instructions of its own, and video memory grows the
same way. The Window Server never needed a change; it believes the kernel. So now
every 68040 machine comes up at 1920 x 1080: the cube in four greys, the color station
in its 4096 colors. The cube has 1 MiB of video memory for it instead of 256 KiB, and
the color station 8 MiB instead of 2.

We did look for an easier way first, high and low. There isn't one in the hardware: no
register on a non-turbo board reports a screen size, so no answer MacXT could give
would reach NeXTSTEP. The only other route we found described anywhere is to patch
NeXTSTEP itself on a copy of its disk, the same constants in the same kernel. MacXT
changes them in memory instead, so the disk image and the ROM file stay exactly as
they were.

OPENSTEP 4.2 came last. It has a later kernel, compiled differently, and almost none of
the instructions MacXT looked for are in it the way NeXTSTEP 3.3 has them: at
1920 x 1080 a NeXTstation Turbo Color halted on a fault while starting, just as it once
did with NeXTSTEP 3.3. The design had not changed, though. A turbo board's size is still
read from the same two registers, the other boards' sizes are still constants in the
second branch of the same functions, and the monochrome pointer is still drawn with the
longs of a row built in. Only the instructions differ. The color turbo board's 2 MiB is
a `MOVEQ #32` and a `SWAP` where there was one long constant, the non-turbo constants go
through other registers, and each of the two pointer functions carries the turbo count
and the non-turbo count one after the other. MacXT now knows both kernels' instructions
and changes whichever it finds in memory. The NeXTdimension driver was the same story in
small: OPENSTEP's hands over the slot number through an address register, so different
bytes follow the two `PEA`s, and MacXT accepts either. The i860's kernel needed nothing
new; its five instructions are in OPENSTEP's as they are in NeXTSTEP's.

Where it stands, each machine started from a copy of an installed NeXTSTEP 3.3 disk at
1920 x 1080:

| Machine | ROM | Picture | Checked |
| --- | --- | --- | --- |
| NeXTcube | Rev 2.5 v66 | four greys | Workspace, pointer, dragged window |
| NeXTstation Color | Rev 2.5 v66 | 12-bit color | Workspace, pointer, dragged window |
| NeXTcube Turbo | Rev 3.3 v74 | four greys | Workspace, pointer, dragged window |
| NeXTstation Turbo Color | Rev 3.3 v74 | 12-bit color | Workspace, pointer |
| NeXTcube with NeXTdimension | Rev 2.5 v66 | 32-bit color, on the board's screen | Workspace, pointer, dragged window |

"Workspace" means it fills the screen with the dock at the right edge. "Pointer" means
it went to the bottom right corner and came back, drawn in one piece. "Dragged window"
means the File Viewer was moved by its title bar and drawn with its contents where it
landed. A NeXTcube Turbo with the board reached the Workspace too, and the pointer
moved. This was measured in the test harness, which reads the emulated screen; in the
window application each of the five was seen to open 1920 wide with the Workspace, from
a capture of the window. Nobody has sat down and used the mouse and keyboard in them
yet, and no application has been run on the big screen.

The same five, started from a copy of an installed OPENSTEP 4.2 disk at 1920 x 1080:

| Machine | ROM | Checked |
| --- | --- | --- |
| NeXTcube | Rev 2.5 v66 | Workspace, pointer |
| NeXTstation Color | Rev 2.5 v66 | Workspace, pointer |
| NeXTcube Turbo | Rev 3.3 v74 | Workspace, pointer |
| NeXTstation Turbo Color | Rev 3.3 v74 | Workspace, pointer, and again after a reset |
| NeXTcube with NeXTdimension | Rev 2.5 v66 | Workspace, pointer |

That is from the test harness too; in the window application the NeXTstation Turbo Color
and the NeXTcube with the board were seen to open 1920 wide with the Workspace. The five
NeXTSTEP 3.3 machines were started again afterwards and came up as before.

The limits are worth knowing:

- All of it is matched to NeXTSTEP 3.3 (kernel mk-171.9), to OPENSTEP 4.2 and to the
  Rev 2.5 v66 and Rev 3.3 v74 ROMs. Every change is found by the instruction's own
  bytes, not by its address, so another version either has the same instructions or is
  left alone; no other was tried. A NeXTdimension kernel without them stops the machine with a message.
- It needs a 68040. A 68030 cube stays at 1120 x 832, and Machine > Screen Size is off
  for it.
- With a NeXTdimension board the big screen is the board's; the MegaPixel Display
  beside it keeps 1120 x 832.
- The monochrome pointer's row length is held in an instruction that takes 127 longs
  at most, which is a screen 2032 pixels wide. 1920 x 1080 is the only other size
  offered so far.

The code for all of this is in one file, [`Sources/MacXT/ScreenSize.swift`](Sources/MacXT/ScreenSize.swift).

### Build

Requires macOS 14 or later, Swift 6 and Metal.

```sh
swift build -c release    # .build/release/MacXT
swift test
Bundle/make-app.sh        # .build/MacXT.app
```

### More

- [COMMAND_LINE.md](COMMAND_LINE.md): downloading the signed app, compiling on the
  command line and building the app; the options and the menus; and the steps to
  install NeXTSTEP 3.3 on a new hard disk image. No ROM, operating system or disk image
  is included.
- [DSP_EMULATION.md](DSP_EMULATION.md): the DSP56001 and the ATC Sound Fix, with what
  was measured.
- [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md): how each part works, what was
  measured and what is not done, the hardware reference, and the development log cycle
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
