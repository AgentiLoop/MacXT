# MacXT development details

MacXT by Todd Bruss. The [M68K](https://github.com/AgentiLoop/M68K),
[I860](https://github.com/AgentiLoop/I860) and [DSP56003](https://github.com/AgentiLoop/DSP56003)
Swift packages are by Todd Bruss.

How each part of MacXT works, what was measured, and what is not done. This is the
development log that used to be in [README.md](../README.md), unchanged: the newest work is
first, and each section describes the state at its cycle, so an older section can say
that something is missing which a newer one adds.

The first three sections are the longer accounts that stood in the README until the
[user guide](USERGUIDE.md) was written: the ATC Sound Fix, the NeXTdimension board, and
how the 1920 by 1080 screen came about under NeXTSTEP 3.3 and OPENSTEP 4.2. They are
as they stood there, but for one sentence that pointed to this file. The log by cycle
follows them.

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
[I860](https://github.com/AgentiLoop/I860), an Intel i860 XP. Around it MacXT models the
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
been run there yet. The measurements are further down in this file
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

The code for all of this is in one file, [`Sources/MacXT/ScreenSize.swift`](../Sources/MacXT/ScreenSize.swift).

### The NeXTcube and the NeXTstation Color at 1920 by 1080 (cycle 65)

The two non-turbo machines take the 1920 by 1080 screen on their own display now. Their
board has no register that says how big the screen is, and NeXTSTEP 3.3's kernel has
the size built in; MacXT changes it there while the kernel is being loaded
(`NeXTBus.extendKernelVideoMemory`, which goes on to `describeScreenToKernel` for a
non-turbo board). All of it is in `Sources/MacXT/ScreenSize.swift`. Addresses are those
of kernel mk-171.9, read from a dump of main memory; each instruction is found by its
bytes and occurs once in the kernel, except where two are named.

- **The cube's screen** is described at `$0409762E`, the branch of the monochrome
  function that a turbo board does not take: `MOVE.L #1120,D3; MOVE.L #1152,D2; MOVE.L
  #832,D4` (pixels shown, pixels in a row, rows). The rows of video memory are `MOVE.L
  #910,D0; SUB.L D4,D0` at `$0409770C`, now the screen's height and 78. The pointer's
  two functions have `MOVEQ #72,D5` for this board at `$040978B8` and `$04097A54` (70
  for a turbo board, cycle 64), now 120.
- **The color station's screen** is a function of its own, `$04097DA2`: `MOVE.L
  #2304,D0` (bytes in a row), `MOVE.L #1120,8(A0)`, `MOVE.L #1152,D0`, `MOVE.L
  #832,16(A0)`, the picture's bytes `$1D4000` as `MOVE.L` once and `ORI.L` twice, and
  the bytes after the picture, which the kernel works out as 78 times 2304 with `LEA
  (A1,D0.L*8),A1` and `ASL.L #8,D0`. In place of that sum there is now `MOVE.L
  #299520,D0` and a branch to where the sum's own branch went. The pointer was drawn
  right on the color station without a change.
- **The ROM.** The Rev 2.5 v66 ROM starts a monochrome board out of video memory as the
  turbo ROM does: `LEA ($0B03F800,A5),SP` at `$01000216`, and a buffer for its first
  messages at `$0B03A800` to `$0B03AC00`, straight after NeXT's picture (`$01000CFC`,
  `$01000D16`, `$01000D1E`). `movingEarlyGlobals` moves all four addresses up by what
  video memory has grown, as it does the turbo ROM's five, and `videoMemoryBytes`
  counts the 22 KiB. Without this the ROM stopped at once with a read at `$AAAAAE4A`.
  The color station's ROM starts in main memory. The display's description in the ROM
  was already found in this ROM too (`describingScreen`).
- **Video memory.** The cube: 1 MiB at `$0B000000` instead of 256 KiB, in rows of 480
  bytes. The color station: 8 MiB at `$2C000000` instead of 2, in rows of 3840 bytes.
  The kernel maps 16 MiB there in any case. The Window Server takes the screen from
  the kernel and needed no change.
- **Which machines.** Another size than NeXT's is refused without a 68040
  (`MachineError.screenUnsupported`): the 68030 board's ROM (Rev 1.2) has no display
  description of the shape `describingScreen` looks for. Machine > Screen Size is off
  for those, and on for every 68040 machine.

Measured in the test harness on copies of the installed hard disk, Rev 2.5 v66 ROM, each
machine at 1920 by 1080: the kernel's console is drawn in the middle of the wide
screen; the Workspace fills it with the dock at the right edge (four greys on the cube,
color on the station); the pointer went to the bottom right corner and back by (200,
100), drawn in one piece; the File Viewer, dragged by its title bar, was drawn with its
contents at its new place. Run again after the change: both machines at 1120 by 832,
and the NeXTcube Turbo and NeXTstation Turbo Color at 1920 by 1080, all as before. The
window application, started with `--screen 1920x1080` and with `--color --screen
1920x1080`, showed each Workspace in a window 1920 wide (from captures of the windows);
mouse and keyboard were not tried in them by hand. No application was run.

Not done: other versions of NeXTSTEP, whose kernel would have to have the same
instructions (what one without them does was not tried); the 68030 board.

### The monochrome NeXTcube Turbo at 1920 by 1080 (cycle 64)

A NeXTcube Turbo without a NeXTdimension board, given the 1920 by 1080 screen, halted
in the ROM after 12 million instructions (a write at `$03FFFFF0` with the program
counter at `$AAAAAAAA`). It starts NeXTSTEP 3.3 to the Workspace now. Two things were
wrong, both only on the monochrome turbo board, and both are in
`Sources/MacXT/ScreenSize.swift`.

- **The ROM's first stack.** Until it has sized main memory, the Rev 3.3 v74 ROM of a
  monochrome turbo board works out of video memory: `ADDA.L #$3F800,SP` at `$010004D0`
  puts the stack's end and its globals 2 KiB below the top of 256 KiB, with the
  exception vectors `$400` after them and a buffer for its first messages at `$3FE00`
  (`ADDI.L #$3FE00,D4` at `$01001020` and `$01001170`; `ADDI.L #$40000,D0` with `MOVE.L
  D0,232(A3)` at `$01001052` and `$010011A6`). NeXT's picture ends at `$38E00`, so that
  was behind it. A 1920 by 1080 picture is `$7E900` bytes: the ROM cleared the screen
  with its `$AAAAAAAA` grey and its stack with it. The color boards start in main memory
  (`$04000800`) and were never affected. `NeXTBus.movingEarlyGlobals` changes those five
  instructions in the machine's copy of the ROM to the top of the bigger video memory
  (1 MiB, so `$FF800`, `$FFE00` and `$100000`), and `videoMemoryBytes` counts the 2 KiB.
  A ROM without the instructions is left as it is.
- **The pointer.** With the ROM past that, NeXTSTEP came up, but the pointer was drawn in
  sixteen pieces 160 pixels apart. The kernel draws it on a monochrome board itself, and
  its two functions (mk-171.9, `$0409784A` to show it and `$04097A2A` to take it off)
  have the longs in a row built in: `MOVEQ #70,D5` on a turbo board, 72 otherwise.
  `NeXTBus.extendKernelVideoMemory` now gives both this screen's, 120, found by `#313`
  followed by `MOVEQ #70,D5; MOVE.L D5,-n(A6)`. `MOVEQ` holds 127 at most, so this
  reaches a width of 2032 pixels; a wider screen would leave the pointer as it was.

- **`--rom` with `--turbo`.** Since cycle 62 a window opened with `--turbo` or `--color
  --turbo` lost the ROM named with `--rom`: choosing another kind of board brings that
  board's remembered ROM along, and the options were read in the order that let it. The
  machine is read first now.

Measured in the test harness on copies of the installed hard disk, NeXTcube Turbo with
the Rev 3.3 v74 ROM at 1920 by 1080: the ROM monitor and the kernel's console draw on the
wide screen; the Workspace fills it in four greys with the dock at the right edge; the
pointer went to the bottom right corner, back by (200, 100) and to the top left, each
time drawn in one piece where it should be; the File Viewer, dragged by its title bar,
was drawn with its contents at its new place. Run again after the change: the
NeXTstation Turbo Color at 1920 by 1080 (602 colors, pointer to the corner and back) and
the NeXTcube Turbo at 1120 by 832, both as before. The window application, started with
`--turbo --screen 1920x1080`, showed the grey Workspace in a window 1920 wide (from a
capture of the window).

### A 1920 by 1080 screen on the NeXTdimension board (cycle 63)

Machine > Screen Size > 1920 × 1080 with a NeXTdimension board installed, or `--screen
1920x1080` with `--dimension`, gives the board's screen that size, in a non-turbo or a
turbo NeXTcube. The MegaPixel Display of a machine with the board keeps 1120 by 832, and
the window takes the size of the screen it shows. The code is at the end of
`Sources/MacXT/ScreenSize.swift`; NeXT's software was read from the NeXTSTEP 3.3 disk
(`/usr/lib/NextStep/Displays/NeXTdimension.psdrvr`) and disassembled.

- **Where the size comes from.** `reloc`, the Window Server's driver, calls
  `NXRegisterScreen` for each board with the size built in (`PEA 832; PEA 1120; CLR.L
  -(SP); MOVE.L D2,-(SP); MOVE.L A2,-(SP)`, 1124 bytes into its text). The i860's kernel
  is sent the screen's bounds by the host and keeps them at `$F80C3808`.
  `DimensionBoard.describingScreen(_:inDriver:)` puts the size into those two
  instructions in what a disk returns (`SCSITarget.dimensionScreen`, set by `NeXTBus`
  for every disk of a machine whose board has another screen). The image file is not
  changed.
- **The i860's kernel** (the `__I860` segment of `NDserver`, a Mach-O file loaded at
  `$F8000000`) has three things built in, each in instructions that occur once in it:
  the extent of video memory it maps (`orh 0x40,r0,r21` at `$F8002D38` and `orh
  0x40,r0,r19` at `$F8002D60`, 4 MiB), the bytes in a row of the screen's bitmap (`or
  0x1200,r0,r21` at `$F8002E94`) and the pixels in a row where it draws the pointer (`or
  0x480,r0,r28` at `$F8008D34`, `or 0x480,r0,r16` at `$F8008F08`).
  `DimensionBoard.describeScreenToKernel` finds the five in the first megabyte of the
  board's main memory and changes their immediates. `Dimension.run` calls it when the
  i860 has left the boot ROM's CS8 mode, which is when it starts the kernel that the
  host loaded, and again after each reset of the board. A kernel without exactly those
  instructions halts the machine with "The NeXTdimension board's software is not
  NeXTSTEP 3.3's".
- **The board.** Video memory is 8 MiB for 1920 by 1080 (the picture at 32 bits a pixel
  in a power of two), in rows of the screen's width instead of 1152 pixels, and repeats
  through the 16 MiB at `$FE000000`. All four banks of main memory are filled (64 MiB
  instead of 32); how much of that a bigger screen's windows take was not measured.
  NeXT's own size leaves the board exactly as it was.

Measured in the test harness on copies of the installed hard disk, NeXTcube with the Rev
2.5 v66 ROM: NeXTSTEP 3.3 reports "64 Mbytes of DRAM installed" and "NeXTdimension server
running", and the Workspace fills 1920 by 1080 on the board's screen with the dock at the
right edge. The pointer went to the bottom right corner and was drawn 200 pixels left of
it and 100 above after moving back by that much. The File Viewer, dragged by its title
bar, was drawn with its contents at about (1313, 573). The system log has no
"NeXTdimension Trap". A NeXTcube Turbo with the board (Rev 3.3 v74 ROM), which had not
been tried before, reached the same Workspace at both sizes. `dimensionBootsToTheWorkspace`
takes `MACXT_DIMENSION_SCREEN=1920x1080` (54 seconds in a release build, 53 without). In
the window the application showed the 1920 by 1080 Workspace, checked from a capture of
the window; mouse and keyboard were not tried in it by hand.

Not done: other versions of NeXTSTEP (the driver and the kernel are found by their
instructions, so another version's would have to have the same ones); no application was
run on the big screen. Found on the way: a monochrome NeXTcube Turbo with 1920 by 1080
on its own display halted in the ROM after 12 million instructions; cycle 64, above,
is about that.

### Machines to pick, and a remembered setup (cycle 62)

The toolbar's CPU, machine, ROM and NeXTdimension controls are one menu
(`MachineItems` in `Sources/MacXT/MachineSetup.swift`), and the window remembers what
was chosen.

- **`MachineSetup`** is everything chosen before Start: processor, board, ROM, the
  NeXTdimension EEPROM, screen size, hard disk, the disc and the floppy disk, and the
  Machine menu's settings. `EmulatorSession.setup` reads and sets it. Set while a
  machine runs, it is what the next Start builds; the running machine keeps what it
  has, also in its drives.
- **`MachineStore`** keeps three keys in the user defaults, as property lists: `ROMs`,
  `LastMachine` and `Machines`. The domain is `com.agentiloop.MacXT` for the application
  and for a build run without its bundle alike. Every change of the setup is written at
  once. What does not read back (another version's, or edited by hand) counts as not
  there.
- **A ROM for each kind of board** (`ROMKind`: non-turbo, turbo, NeXTdimension). A ROM
  chosen for a machine is the ROM of every machine with that kind of board, so a change
  between a turbo and a non-turbo machine changes the ROM with it.
- **`MachinePreset`**: the five ready-made machines. They set the processor, the board
  and whether the NeXTdimension board is in; disks, screen size and settings stay.
- **`SavedMachine`**: a setup under a name. The menu shows it as chosen while the
  processor, the board and the NeXTdimension board are still its own; a disk may change.
- **Command line.** A window opened with any `--` option reads the ROM files and the
  saved machines but not the last setup, and writes nothing of its own accord
  (`EmulatorSession.remembers`); saving a machine by name still does.
- **Start** refuses with the path when a chosen file is missing, and asks for a ROM
  that was never chosen. The window opens without starting.
- **Machine > Screen Size** has a size off that the machine chosen cannot have
  (`MachineType.takes`); the choice is kept for a machine that can.

Tested: seven tests in `MachineSetupTests.swift`, each with user defaults of its own.
In the window, on a copy of the installed hard disk: NeXTcube with NeXTdimension picked
from the menu and the hard disk chosen, the application quit and opened again, which
showed the same machine, disk and settings and did not start; Start then brought
NeXTSTEP 3.3 to the Workspace on the board's screen. A machine saved as "Color 3.3"
appeared in the menu and as the toolbar's name, was renamed in Manage Machines… and
was the machine chosen after the next launch. NeXTcube Turbo, with no turbo ROM chosen,
opened the panel that asks for it.

### A web browser for NeXTSTEP, rendered on the Mac (cycle 61)

`Guest/WebBrowser/WebBrowser.m` is an application for NeXTSTEP 3.3 (Objective-C, the
3.3 Application Kit, built in NeXTSTEP with the Developer tools). Its window has an
address field, Back, Forward, Reload and scroll buttons, a status line, and a view that
shows a web page. The page itself is a `WKWebView` on the Mac in a window that is never
on a screen (`WebPage` in `WebBrowserHost.swift`). The two talk over a TCP connection to
port 3333 of the gateway, which `UserNetwork.addService` gives to a `WebBrowserService`
inside MacXT; the messages are listed at the top of `WebBrowserHost.swift`.

- **Picture.** Up to 60 times a second the Mac takes a snapshot of the page, converts
  it to the machine's pixels (two-bit gray, or 16 bits with four each of red, green and
  blue; ordered dithering, so that a still page stays still) and sends the 32-pixel
  tiles that changed, run-length coded (`WebFrameEncoder`). NeXTSTEP draws each
  rectangle with `NXDrawBitmap` and answers when the picture is on the screen; the next
  one is not taken before that, so the rate follows what the machine can show.
- **Input.** Mouse clicks, drags and movement, keys with their modifiers, and scrolling
  go to WebKit as the events a real mouse and keyboard would make.
- **Live Page.** While the guest says where the page is (message `L`), the `WKWebView`
  itself is a subview of the guest's view (`PagePane` in the glass, `GuestView`), above the
  picture. WebBrowser asks the window server for its window's place and for the windows in
  front of it up to 50 times a second, 17 while nothing moves (`WebBrowserWraps.psw`), and
  the pane shows only what they leave. Mouse and keys still go through the guest; the wheel
  goes to the page directly. The guest gets a picture only once things have been still for
  0.7 seconds, for what shows when a window in front moves away. Hidden, miniaturized or
  with Live Page off, the web view goes back to its own window and pictures are sent as
  before. So they are with NeXT fonts or less smoothing,
  which the web view would not show (`Session.showPage`), and drawn at one pixel to the
  guest's one, so that unsmoothed text stays so on a Retina display. While a window is
  dragged the pane is lifted and the guest's picture seen, which moves with the window
  exactly; the pane lands 0.15 s after the button is let go of and the window rests.
  `LivePageGuestTests.swift` checks it in a running guest: NeXTSTEP 3.3 on the color
  board and on a NeXTdimension, and OPENSTEP 4.2.
- **Files.** A download that WebKit makes is sent to the machine and saved in
  `~/Downloads` there. When a page opens a file chooser, NeXTSTEP shows an Open panel
  and the chosen file goes to the Mac and to the page.
- **The disk.** `Guest/MacXTTools.img` is a NeXT-format floppy disk with WebBrowser.app
  and its source, made in NeXTSTEP itself; Disk > Insert MacXT Tools Disk puts it in
  the drive, write-protected. The Workspace starts only programs with an icon in their
  `__ICON` segment, so the application has one (`MakeIcon.py`).

Measured in NeXTSTEP 3.3, on a NeXTstation Turbo Color (color) and a NeXTcube (gray),
with the application started from the disk by the Workspace: DuckDuckGo's search page
appears; typing a query and Return shows the results; clicking a result opens
Wikipedia's article; Back returns; an address typed in the field is loaded; the window
resizes the page; a 40,000-byte download arrives in `~/Downloads` with the same
checksum; a 20,337-byte file chosen in the Open panel reaches a page's script with the
same size and sum. While typing, each change was on the NeXT screen about 10 ms after
it was sent, 60 a second; a new page of text took about 0.2 seconds (140–280 KB after
coding). The Mac's side has unit tests, one of them with WebKit itself.

Not done: sound from pages, the pointer's shape over links, a scroll bar, copy and
paste between the page and NeXTSTEP, several windows (a link that wants a new window
opens in the same one), and printing. Text the page's title or address contains
outside ASCII shows as question marks. The picture was judged by text recognition on
the emulated screen, not by eye: the Mac was locked while this was built.

### A network through the Mac (cycle 61)

The Ethernet controllers now have something to be plugged into (`NetworkAttachment`):
twisted pair on the 68040 boards, which the board reports as a good link, and thin wire
on the 68030 board. The window app plugs in a `UserNetwork` (`UserNetwork.swift`), a
private network 10.7.4.0/24 on which the Mac is the gateway. It needs no privileges and
no setting up: the machine's TCP connections and UDP datagrams are carried by ordinary
sockets of the MacXT process (Network framework), so to the outside they are the Mac's
own. A connection to the gateway address 10.7.4.1 reaches the Mac's loopback address;
10.7.4.53 is a name server that passes queries to the Mac's.

NeXTSTEP 3.3 with its factory settings configures itself on it. Measured, with the Rev
2.5 v66 ROM on the NeXTcube and the Rev 3.3 v74 ROM on the NeXTstation Turbo Color, each
step the system takes while it starts:

1. BOOTP with NeXT's vendor area gives the address 10.7.4.20 ("en0: address automatically
   set"); an ICMP address mask request gives the netmask.
2. "Who am I?" (the boot parameter program's WHOAMI, by broadcast through the port
   mapper's indirect call) gives the host name `next`.
3. `routed` asks for routes and is told the default route by RIP, which the gateway
   also announces every 30 seconds.
4. NeXTSTEP looks for a parent NetInfo domain by broadcast, and without one waits at
   startup ("Still searching for parent network administration (NetInfo) server").
   The gateway therefore serves one (`NetInfoServer`, `NetInfo.swift`): a read-only
   domain "network" with the machine, the gateway and, in /locations/resolver, the name
   server, which is how NeXTSTEP comes to resolve names with no file edited. NeXTSTEP
   binds to it and reads it over TCP.
5. The gateway answers NTP with the Mac's time.

From the Terminal in NeXTSTEP 3.3 the following worked: `telnet mac 8081` to a server
on the Mac, with text passing both ways; `telnet example.com 80` and an HTTP request
answered from the Internet (the name resolved through 10.7.4.53); `/etc/ping 1.1.1.1`.
The TCP side keeps to the machine's window, sends again what is not acknowledged and
closes each direction separately. Connections to gateway ports can also be given to
services inside MacXT (`UserNetwork.addService`), which is how NetInfo and the web
browser are served.

Not done: connections from outside to the machine, IP fragments from the machine (NFS
over UDP with large blocks would need them), other IP protocols, and a way to see the
machine from other computers. DHCP is not answered: NeXT's systems use BOOTP.
With the network attached NeXTSTEP is called `next` instead of `localhost`, and gets its
time of day from the Mac while it runs. Machine > Network (`--no-network`) leaves the
connector empty, as before.

### Apple SuperDrive and host optical media

Physical CD-ROM support uses the same read-only `Media` path as CD images; an Apple
SuperDrive must expose inserted media to macOS. This is not USB or SCSI command
passthrough. The guest uses the emulated CD-ROM target.

**Discovery.** `HostDisc.inserted()` enumerates whole `IOCDMedia`, `IODVDMedia` and
`IOBDMedia` objects, deduplicates BSD names and constructs `/dev/rdiskN` URLs
(`Sources/MacXT/Media.swift:111–149`). Empty drives are not entries. The menu refreshes
every three seconds (`Sources/MacXT/MacXTApp.swift:527–535`).

**Reads.** Device capacity and block size come from `DKIOCGETBLOCKSIZE` and
`DKIOCGETBLOCKCOUNT`. Device media is not writable. Reads are block-aligned; for
2352-byte sectors the reader checks the Mode 1 header and returns the 2048 data bytes
(`Sources/MacXT/Media.swift:38–101`). This is not audio-CD playback, Mode 2 decoding
or disc burning.

**Ejection.** The guest's eject clears MacXT's selected CD URL
(`Sources/MacXT/MacXTApp.swift:648–655`). Eject in the guest before changing media;
physical ejection from the SuperDrive remains a separate macOS operation. The menu
selects a raw device or detaches media, rather than sending hardware tray commands
(`Sources/MacXT/MacXTApp.swift:458–493, 833–849`).

The cycle-60 evidence below records a raw-device test using an attached image, not a
physical optical drive. That validates neither an Apple SuperDrive hardware combination
nor every disc format. No new physical-hardware test is claimed by this documentation
update. See the [user workflow](USERGUIDE.md#apple-superdrive-and-physical-cd-roms)
and [CLI example](COMMAND_LINE.md#physical-cd-roms-and-apple-superdrive).

### Sound, a CD-ROM drive and a floppy disk drive (cycle 60)

**Sound.** What the guest sends to its sound output is played on the Mac
(`SoundBuffer.swift`, `SoundPlayer.swift`): the samples the output loop takes from the sound-out DMA channel
go, with the volume control applied (attenuation in 2 dB steps for each channel, mute,
de-emphasis), into a `SoundBuffer`, and an `AVAudioEngine` source node plays that. 22.05
kHz sounds arrive doubled, by repetition or with zeros, as the guest asks. The output
loop keeps exactly 44.1 kHz of guest time, and while a sound plays the machine runs at
real speed, so that the guest supplies samples as
fast as the Mac plays them. Machine > Sound (`--no-sound`) silences it. Measured: `sndplay
/NextLibrary/Sounds/Basso.snd` in NeXTSTEP 3.3 delivered the file's samples unchanged.
Not done: the DSP56001 (NeXTSTEP uses it to decompress some sound files, DarkForest's
among them), sound input, and listening to the result on a real speaker by ear.

**CD-ROM drive.** `SCSITarget(cdROMDrive:)` is a drive of MacXT's own (`MacXT CD-ROM DRIVE`), at
the SCSI ID after the hard disk: device type 5, removable, 2048-byte blocks. Without a
disc it answers NOT READY; START STOP UNIT with the eject bit empties it. What it reads
is a `Media` (`Media.swift`): an image file, or the raw device of a disc in one of the
Mac's own drives, which is read in whole device blocks. `HostDisc.inserted()` lists those
discs through I/O Kit. Measured with NeXTSTEP 3.3: an `.iso` inserted after startup
appears in the Workspace, Disk > Eject there empties the drive, and another disc can
follow; the Rev 3.3 v74 ROM starts the installer from the drive (`bsd(1,0,0)sdmach
rootdev=sd1`). The Rev 2.5 v66 ROM does not start up from a device of type 5 ("no SCSI
disk"); it needs the boot floppy disk. NeXTSTEP waits for an empty drive while it starts
up (about 100 million instructions), which is why Machine > CD-ROM Drive can leave the
drive out. A host device was tested with a disk image attached as a raw device, not with
a disc in a real drive: no such drive was at hand.

**Floppy disk drive.** `Floppy.swift` is the Intel 82077AA with one drive, for the 68040
machines: images of 720 KiB, 1.44 MiB and 2.88 MiB, read, written and formatted in place
through the SCSI DMA channel, which the floppy control byte hands to the controller. The
commands are those NeXTSTEP 3.3 and the ROM use (READ DATA, WRITE DATA, FORMAT TRACK,
READ ID, RECALIBRATE, SEEK, SENSE INTERRUPT STATUS, SPECIFY, CONFIGURE, PERPENDICULAR
MODE); the chip's others stop the machine with a message. Seeks and sectors take the
time they would on a drive. Measured: the Rev 2.5 v66 ROM starts the NeXTSTEP 3.3 boot
floppy disk with `bfd`, the installer's first part completes from the CD-ROM and the
restarted machine shows the graphical installer's package list; a DOS disk inserted
after startup appears in the Workspace, which writes to it; a blank image is initialized
by the Workspace with a NeXT file system and then mounted. A machine made without
`floppyDrive` keeps the earlier model of a controller with no drive.

The Disk menu and the toolbar's CD-ROM and Floppy menus insert and eject while the
machine runs; see [COMMAND_LINE.md](COMMAND_LINE.md).

### NeXTdimension: 32-bit color on a NeXTcube (cycle 57)

A NeXTcube can now have a **NeXTdimension** board in NextBus slot 2: NeXT's 32-bit
color board with its own Intel i860 processor. NeXTSTEP 3.3 finds it, loads its i860
kernel onto it and puts the Workspace on the board's screen.

```sh
.build/release/MacXT --rom "$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
    --hd "$HOME/Documents/MacXT/nextstep33-hd.img" \
    --dimension "$HOME/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin"
```

`--dimension` names the board's 128 KiB EEPROM image (the toolbar's NeXTdimension menu
chooses the same file). The image is copied into memory; nothing is written to the
file. The machine then has two screens. The window follows the one that was drawn on
last, which is the boot console on the MegaPixel Display and then the board's screen;
**Machine > Show Display** fixes it to one of them.

- **The i860** is a separate Swift package, [I860](https://github.com/AgentiLoop/I860) (XP/N11),
  under the MIT License. Every file of it is written from Intel's i860 Microprocessor
  Programmer's Reference Manual; its `Documentation/` records which rule came from
  which page.
- **The board** (`Sources/MacXT/Dimension.swift`): 32 MiB of main memory in two banks,
  4 MiB of video memory (32 bits a pixel, rows of 1152 pixels of which 1120 are shown),
  the EEPROM with its flash commands, the memory controller (CSR0–2, interrupts, the
  retrace flags), the data path registers, the Bt463 RAMDAC and the board's NBIC
  registers. The host reaches it in slot space `$F2000000` and board space `$20000000`;
  the board's interrupt is the host's remote interrupt, level 5. Not verified against
  NeXT hardware documentation.
- **Time.** The i860 runs 33 instructions for each microsecond the host's instructions
  take, on the same thread, after every batch of at most 512 host instructions. Its
  idle loops (the boot ROM's wait for the host, and its kernel's) are passed over
  instead of executed, like the host's.

Not modelled: video input and output (the chips on the board's IIC bus only take what
is written), JPEG, video DMA, and more than one board. The board is offered for any
cube; only the non-turbo NeXTcube with the Rev 2.5 v66 ROM was tried.

Measured in the test harness with a copy of the installed hard disk
(`dimensionBootsToTheWorkspace`, 33 seconds in a release build):

- The board's boot ROM passes its self-test and waits; the console then prints
  "NeXTdimension Board in Slot 2: ROM Version 43, Memory Controller step 1, i860 step
  C.1, 32 Mbytes of DRAM installed" and "NeXTdimension server running".
- The i860 leaves the ROM, turns paging on and runs NeXT's kernel; at 400 million host
  instructions the board's screen shows the Workspace and the File Viewer, with 1013
  distinct colors (the 12-bit color station's desktop has 602).
- The pointer follows the mouse on the board's screen.

```sh
MACXT_DIAG_ROM="$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
MACXT_DIMENSION_ROM="$HOME/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin" \
MACXT_BOOT_DISK="$HOME/Documents/MacXT/nextstep33-hd.img" MACXT_BOOT_SCREEN=/tmp/dimension.png \
swift test -c release -Xswiftc -enable-testing --filter dimensionBootsToTheWorkspace
```

The test copies the disk image before it boots from it. The window app was started the
same way on a copy of the disk and showed the Workspace from the board's screen (checked
from a capture of the window); mouse and keyboard were not tried in it by hand. Nothing
beyond the Workspace's first picture and the pointer was exercised: no application was
run on the board's screen.

### A 1920 by 1080 screen on the turbo machines (cycle 58)

Machine > Screen Size > 1920 × 1080, or `--screen 1920x1080` on the command line, starts a
NeXTcube Turbo or NeXTstation Turbo Color with a 1920 by 1080 guest screen instead of
1120 by 832; the window takes that size and keeps its 16:9 shape. No NeXT had such a
display. It works because NeXTSTEP 3.3 reads a turbo board's screen size from hardware:
the display counts in the low 12 bits of the turbo memory controller's two timing
registers (`$02200088`, width in units of four pixels, and `$0220008C`, height; kernel
mk-171.9 at `$04097EF6` for color and `$040975F0` for monochrome, read from a memory
dump). `TMC.screen` reports the chosen size there. Three more things follow from it:

- **The ROM** describes the display itself (`km_coninfo`, 804 bytes into its globals)
  with built-in sizes. `NeXTBus.describingScreen` changes that in the machine's copy
  of the ROM, never in the file, and brings the ROM's CRC-32 (the long at offset 26,
  over everything after the 30-byte header) up to date; without that the ROM's first
  test fails and it only blinks the LED.
- **Video memory** grows from 2 MiB to 8 MiB (256 KiB to 1 MiB monochrome).
- **The kernel** has the extent of video memory built in (2 MiB of color, 936 rows of
  monochrome) and halts on a fault while starting when the picture is bigger.
  `NeXTBus.extendKernelVideoMemory` finds those two instructions in RAM while the
  kernel is being loaded and gives them the real extent.

Measured in the test harness with a copy of the installed hard disk on the NeXTstation
Turbo Color (Rev 3.3 v74 ROM): the ROM monitor and the kernel's console draw on the
wide screen, NeXTSTEP starts to the Workspace with the desktop filling 1920 by 1080 and
the dock at the right edge, the pointer follows the mouse and a key is taken. The
non-turbo machines keep 1120 by 832: their kernel has that size built in.

### The guest's clock shows the host's time (cycle 56)

The clock chip already started at the host's time, but NeXTSTEP 3.3 did not use it: at
startup the kernel compares the chip with the time its root file system was last written
(`fs_time` in the superblock) and, when they are more than 90 days apart, prints
"WARNING: preposterous time in Real Time Clock", takes the file system's time and sets
the chip to it (kernel mk-171.9, `inittodr` at `$040651FC`, read from a memory dump). A
disk installed from the 1994 CD therefore kept the guest in November 1994.

The window app now gives its disks the host's time (`SCSITarget.clockTime`): a read of
the root superblock returns a minute before it in `fs_time` while the stored value is
more than 60 days away. The image file is not changed by this; the guest writes the
field itself the next time it updates the superblock. Measured in the test harness on
copies of the installed hard disk, on the NeXTcube and the NeXTstation Turbo Color: no
warning, the kernel no longer rewrites the chip, the Workspace clock shows the host's
date and local time (the guest's time zone setting applies), and the guest stores a
2026 `fs_time`.

The guest keeps time with its own timer interrupts, which count emulated time. With
"Real speed" off the emulation runs faster than a 25 MHz machine whenever the guest is
busy, so the clock gains: about a minute and a half over a startup (160 emulated
seconds in about 85 host seconds), and more with use. With "Real speed" on it keeps
the host's rate.

### NeXTstation Color, and a start on the turbo boards (cycle 53)

The machine is now a choice: the monochrome **NeXTcube** as before, or the non-turbo
**NeXTstation Color** (the Machine menu in the window, `--color` on the command line,
68040 only, same `Rev_2.5_v66.BIN` ROM). The color station reports system type 3 in
SCR1 and has four 8 MiB RAM banks (32 MiB), 2 MiB of video memory at `$2C000000` with
one 16-bit word per pixel (4 bits each of red, green and blue: 4096 colors), the Bt463
RAMDAC registers at `$02018100` (`Sources/MacXT/Bt463.swift`, storage only) and the
color video command register at `$02018180` with its retrace interrupt. It has no
memory-write-function aliases, NBIC or NextBus; those addresses are bus errors.
Not verified against NeXT hardware documentation.

Measured in the test harness with a copy of the hard disk installed on the cube: the
ROM reports 32 MB and "System test passed", NeXTSTEP 3.3 starts and the Workspace is
up at 800 million instructions with a color desktop (602 distinct colors on screen).
Not yet tried in the window by hand. A CPU board's video is either 2-bit grey or this
12-bit color; the only other format is the NeXTdimension board's 32-bit picture, and
that board runs its own i860 processor; it was added in cycle 57, above. There is no
256-color mode to emulate.

**Turbo machines (cycle 55).** The Machine menu also offers **NeXTcube Turbo** and
**NeXTstation Turbo Color** (`--turbo`, with `--color` for the station). They need a
turbo ROM (`Rev_3.3_v74.BIN`) and the 68040. Modeled: four 32 MiB RAM banks (128 MiB),
video memory at `$0C000000`, the turbo SCR1/SCR2 reset values and interrupt mask, the
turbo memory controller (`Sources/MacXT/TMC.swift`, with its video interrupt), the ADB
controller with no devices (`Sources/MacXT/ADB.swift`; keyboard and mouse stay on the
keyboard/mouse interface, as revision 1), the turbo DMA CSR commands and SCSI flush, the
turbo Ethernet controller (`Ethernet.turbo`, no network attached) and the turbo floppy
identity bytes. Not verified against NeXT hardware documentation.

Measured in the test harness with a copy of the hard disk installed on the cube: the
v74 ROM reports "CPU MC68040 33 MHz", 128 MB and "System test passed"; both machines
start NeXTSTEP 3.3 to the Workspace by 900 million instructions, the station with the
same color desktop as the non-turbo one; the pointer follows the mouse. Not yet tried
in the window by hand. Still the non-turbo versions: the clock chip (the turbo boards
have an MCCS1850; the old chip's protocol is answered) and device timing, which runs
at 25 MHz, not 33. The Turbo Color station draws the same 12-bit color as the non-turbo
one. There is no color NeXTcube: a cube gets color from a NeXTdimension board
(32-bit, with its own i860 processor; cycle 57).

### Sound output without sound (cycle 52)

NeXTSTEP's system beep starts sound output with KMS command `$1F`, which used to halt
the emulator ("Unimplemented KMS command $1F") — for instance on a stray click while
the installer's final "Restart" panel was up. Sound output is now run without host
audio (`Sources/MacXT/KMS.swift`,
`DMAController.soundOut`): each request takes up to 2048 bytes from the sound-out DMA
channel, waits 23 µs per sample frame (twice that for doubled 22 kHz samples), raises
the channel's interrupt when a buffer is finished and reports an underrun when nothing
is left. The samples are discarded; nothing is played on the Mac. Sound input still
fails explicitly. Not verified against NeXT hardware documentation.

Measured: a beep on the installed system's Welcome panel runs through two chained
buffers, the DMA interrupt and the underrun, and the guest carries on. A full graphical
installation in the test harness finished at 5.17 billion instructions with
"NEXTSTEP has been installed successfully".

### Window app with disks, keyboard and mouse (cycle 51)

```sh
swift build -c release
.build/release/MacXT --rom "$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
    --hd "$HOME/Documents/MacXT/nextstep33-hd.img" --cd "$HOME/Downloads/NeXTSTEP33/user.iso"
```

`--hd` is a writable hard disk image at SCSI ID 0 (it is written in place); `--cd` is the
disc in the CD-ROM drive at the next ID (until cycle 60 it was a read-only disk with
512-byte blocks). The ROM, Hard Disk and CD-ROM items of the toolbar choose the same
files; Start builds the machine. Use a release build: the machine runs on its own
thread as fast as it can (about 10 million instructions a second here, against 6.25
million for a real 25 MHz machine).

Click the screen to give it the keyboard and capture the mouse; **Escape releases the
mouse**. Command keys go to the guest except Command-Q. Option is the NeXT Alternate key.

- **Mouse** (`KMS.mouse`):
  movement and both buttons. NeXTSTEP multiplies each mouse record by a factor that
  grows with its size (measured: 1, 2, 4, 6, 8, then 10 from size 7). `NeXTMachine`
  sends one record per 16 ms of guest time, sized so the guest's pointer moves by the
  pixels the Mac's pointer moved, at any mouse speed of Preferences: the factors in use
  are read from the kernel (`MouseScaling.swift`).
- **Vertical retrace interrupt**: 68 Hz, armed by the video DMA limit `$EA`.
  NeXTSTEP draws its pointer from it.
- **Real-time clock**: counts guest seconds, so the ROM's clock test passes at any
  emulation speed ("System test passed" instead of error code 91).

How the hard disk image used above was made (measured in exploratory runs with the
hard disk at ID 0 and the installation image at ID 1; not yet an automated test):
at the ROM monitor's `NeXT>` prompt type `bsd(1,0,0)sdmach rootdev=sd1`, answer the
text installer (1, 1, 1), and press Return when it asks to restart. The machine then
boots from the hard disk (`root on sd0`, file systems clean) into the graphical
"Install NEXTSTEP" package window shown by the app.

### Writable SCSI hard disk (cycle 50)

The SCSI bus now takes a device at each of IDs 0–6 (`scsiTargets:` on `NeXTMachine`),
and `SCSITarget(writableDisk:)` attaches a hard disk whose 512-byte blocks are read and
written in place in an image file. (At that cycle only the tests attached one.)

- **Target** (`Sources/MacXT/SCSITarget.swift`): WRITE(6)/WRITE(10), MODE SENSE(6) with
  pages 1, 3, 4 and 0 and a guessed geometry (4 heads, 32 sectors),
  START STOP UNIT and FORMAT UNIT without a defect list. Read-only images still answer
  writes with DATA PROTECT. MODE SELECT, eject and other commands are refused with
  ILLEGAL REQUEST.
- **Controller** (`Sources/MacXT/ESP.swift`, `DMA.swift`): the DATA OUT phase for DMA
  transfer information commands, through the board's DMA channel or, with DMA mode off,
  the CPU-visible FIFO; transfer pad sends zeros. Transfer information without the DMA
  bit fails explicitly in DATA OUT.

This is not verified against drive or chip documentation.

Measured with the v66 ROM, `user.iso` at ID 0 and an empty 1 GiB image at ID 1:

- The kernel reports `MacXT HARD DISK Rev 0001 as sd1 at sc0 target 1 lun 0`.
- The installer's advanced options list both disks. With the second one chosen it
  labels the disk, builds a file system and copies the essential system: about 33,000
  WRITE commands and 300 MB, finished after 1.65 billion instructions (under three
  minutes in a release build). It ends with "Press Return to restart the computer".

```sh
MACXT_INSTALL_DISK=/tmp/nextstep-hd.img MACXT_DIAG_ROM="$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
MACXT_SCSI_MEDIA="$HOME/Downloads/NeXTSTEP33" \
swift test -c release -Xswiftc -enable-testing --filter installsEssentialsOntoHardDisk
```

`MACXT_INSTALL_DISK` must name a file that does not exist; the test creates and keeps
it. `installerWalkthrough` now stops at the installer's last confirmation, with a
temporary hard disk.

Booted alone, a disk installed this way (as the second disk) cannot mount
`/dev/sd1a`; install with the hard disk at ID 0 instead, as described above.

### Keyboard input (cycle 49)

`NeXTBus.key(_:modifiers:down:)` delivers a NeXT key code to the guest through the
keyboard/mouse interface (`Sources/MacXT/KMS.swift`): a record is received, with its
level-3 interrupt, only while the interface is enabled and the guest polls the
keyboard's address. The backquote-and-command combination raises the NMI. Not modelled:
the power key, the keyboard-initiated reset (it fails explicitly) and the mouse.

The opt-in test is now `installerWalkthrough`. At the language prompt it presses "1"
and Return, and the installer moves on to "The startup disk in this computer is: SCSI
Disk at target 0 ... Type 1 to install NEXTSTEP on this disk." (222 million
instructions, about 21 seconds in a release build). At that cycle the only disk it
could offer was the read-only installation image itself.

### Boot to the installer prompt (cycle 48)

With the Rev 2.5 v66 68040 ROM and `user.iso` attached as a disk at SCSI ID 0, the
machine reaches "Type 1 to use the English language and USA keyboard while installing
NEXTSTEP." after 200 million instructions (about 18 seconds in a release build). The
kernel log ends with `root on sd0` and no `errno` line. Reproduce with:

```sh
MACXT_BOOT_DIAG=1 MACXT_DIAG_ROM="$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
MACXT_SCSI_MEDIA="$HOME/Downloads/NeXTSTEP33" MACXT_BOOT_SCREEN=/tmp/prompt.png \
swift test -c release -Xswiftc -enable-testing --filter installerWalkthrough
```

The test (`Tests/MacXTTests/InstallerBootTests.swift`) reads the kernel message buffer
from guest RAM and recognises the screen text with Vision. (In cycle 48 it stopped at
the prompt and was named `bootsToInstallerLanguagePrompt`.)

What changed, each with the device absent rather than emulated:

- **DSP.** SCR2 bits for DSP start, DMA mode, interrupt level and memory are latched
  instead of faulting, and the host port at `$02008000–$02009FFF` reads fixed values
  with no DSP (`$7F`, `$FF`, `$FF`, `$FF`, then zero data) and ignores writes
  (`Sources/MacXT/BoardRegisters.swift`).
- **Laser printer.** New `Sources/MacXT/Printer.swift`: the four CSR bytes and the data
  register at `$0200F000`, transmitter loopback, overrun/underrun and the level-3
  interrupt, with no printer connected.
  A looped-back DMA data request still fails explicitly.
- **Sound control.** KMS commands `$C4` (volume control logic) and `$C7` (one analog
  sample) are accepted and dropped; no sound is played.
  (Sound output DMA runs, silently, since cycle 52; sound input still fails explicitly.)

None of this is verified against NeXT hardware documentation.
The shared M68K fixes of cycles 46 and 47 are what remove the earlier
"Load of /etc/mach_init, errno 14"; M68K is unchanged in this cycle.

### Shared CPU update (cycle 47)

Updated the generic sibling M68K package through `b147b42`: MC68040 MOVES
function codes 0, 3, 4 and 7 now bypass translation, including warm ATC entries,
TTR protection and page tables. Codes 1/2 and 5/6 retain user/supervisor data
translation. This completes missing behavior of an existing instruction, not a
new opcode, and introduces no NeXT-specific CPU code.

Implementation: `../M68K/Sources/M68K/M68KBus.swift:35–57` (compatible bus hook),
`MC68040MMU.swift:100,144–151,248–263` (alternate-space selection and bypass),
and `MC68020Instructions.swift:261–296` (selection around operand access with
restoration on exit). The MC68030 translation path retains its existing behavior.

Three regressions in `../M68K/Tests/M68KTests/MovesAlternateSpaceTests.swift`
cover all eight codes, byte/word/long reads and writes through step/run,
nonidentity code mappings, warm ATC entries, unchanged descriptor history,
protected TTR bypass and restoration after thrown errors. The initial test
recorded 132 issues before the fix. Both builds pass; **249 M68K tests,
125 external-enabled MacXT tests (469.710 seconds), and 50 CLI checks pass**.

Reference actually retrieved with web.run in the final verification of this
cycle: NXP-hosted MC68040UM section 3.2.5, page 3-22 (PDF page index 70),
Table 3-2 and its preceding paragraph. Earlier chat citation markers were
unsupported; the final retrieval verifies the untranslated alternate accesses.

Remaining: alternate-space bus-error TT/TM fields and external signal routing
are not implemented by this change; SSW SIZE and other already documented
CPU limitations remain. **NeXTSTEP boot is still unverified**; no boot improvement
was measured. Metal and custom guest resolutions are unchanged. No external
ROM/media files were modified. No parity folders were supplied.

### Shared CPU update (cycle 46)

M68K commit `3edca29` corrects the special status word of the MC68040
access-error frame (format $7) in `../M68K/Sources/M68K/MC68040.swift:345–369`:

- ATC (bit 10) was never set. It is now set for a translation fault (invalid,
  supervisor-only or write-protected page) and stays clear for a bus error.
- TM came from the S bit in SR. It now names the address space whose translation
  faulted, so a supervisor-mode MOVES through SFC/DFC 1 or 2 into user space
  reports user data (TM 1) rather than supervisor data (TM 5).

This corrects existing exception behavior. It is not a new opcode and adds no
machine-specific code. Reference: M68040 User's Manual section 8.4.6.2
(Figure 8-7 and the ATC and TM field descriptions), Table 3-2 and Table 5-3.
The text was extracted this cycle with `mutool` from the copy at
`web-docs.gsi.de/~kraemer/COLLECTION/MOTOROLA/mc68040.pdf`; the NXP URL returned
an error page to `curl`.

`../M68K/Tests/M68KTests/AccessErrorStatusWordTests.swift` covers 14 fault cases
through both `step` and `run`, plus a MOVES control case (lines 78–155). Before
the fix it recorded 25 issues, all on the SSW; afterward all 246 M68K tests pass.
Both packages build, and 125 external-enabled MacXT tests (444.321 seconds) and
50 CLI checks pass.

Not changed, and still limits of the shared core: SIZE is always reported as
byte; a bus error reports TM from SR and the address the bus put in its fault;
MOVES function codes 0, 3, 4 and 7 are translated instead of bypassing
translation; the MC68030 format $B status word was not reviewed.

No boot improvement is claimed. A research-tab note in project memory
(`boot-research-blocker-chain.md`) reports that this defect caused "Load of
/etc/mach_init, errno 14" in a scratch build with four devices stubbed, and that
the unmodified tree stops earlier, near 161 million instructions, on the SCR2
"DSP memory enable" write. Neither result was reproduced in this cycle: the
repository's disk diagnostic still ends at its 150-million-instruction cap.
Next, in the order that note gives: SCR2 DSP bits, the DSP host port at
`$02008000`, the printer registers at `$0200F000` and KMS command `$C4`, each to
be checked before it is implemented. **NeXTSTEP boot remains
unverified.** Metal and custom guest resolutions are unchanged.

### SCSI selection timing (cycle 45)

Absent targets now raise their disconnect interrupt after the programmed timeout,
rather than immediately (`Sources/MacXT/ESP.swift:46–52,261–270`). Board device
microsecond ticks drive the countdown; reset cancels it. Three regressions cover
deadlines, register changes during selection, reset cancellation, queued commands
and interrupt gating (`Tests/MacXTTests/ESPSelectionTimingTests.swift:15–67`).
Implementation/test commits: `74fa944`, `6bc11da`, `31d3cd5`.

The timeout is the integer `timeout * 8192 * clockconv / 20` microseconds, for a 20 MHz
controller, and the clock-conversion byte is stored directly. This is not
hardware validation of clock encodings or cycle-accurate timing.

The updated disk diagnostic (`3531033`) observes pending flags both setting and
clearing for absent targets 1–6/LUN 0 by 150 million instructions. It no longer
remains at target 1. The final full run ended at PC `$0408651A`; delays returned
9,061 times. The next execution beyond the scan remains to be investigated.
The CD-ROM diagnostic needed a longer bounded budget (`b5d1910`): it printed
"no SCSI disk" at 363,481,934 instructions, retaining the original assertion
rather than accepting an unfinished scan. Counts vary across runs.

Build and diff check passed; **125 external-enabled tests passed** in 444.173
seconds, and **50 CLI checks passed**. **NeXTSTEP boot remains unverified.**
No M68K instructions or Metal rendering changed in this device-timing step;
custom guest resolutions remain unfinished. ROM/media assets were not modified.

### Shared CPU update (cycle 44)

M68K commit `feaa61f` completes a missing MC68040 FRESTORE null-frame case:
only the version byte must be zero; the undefined size byte is ignored
(`../M68K/Sources/M68K/MC68040.swift:749–757`). NXP's MC68040UM,
Figure 9-10(b), page 9-41, was retrieved and visually checked after implementation.
Earlier citation markers in this cycle were unsupported.

Three new regressions cover all 256 size-byte values with indirect and
postincrement addressing, FPU reset and subsequent FSAVE, privilege checks,
and rejection of unknown nonzero versions
(`../M68K/Tests/M68KTests/FRestoreNullFrameTests.swift:6–89`). Before the fix,
the null-frame regression failed with 11,475 assertions; all 244 M68K tests
now pass. Both packages build; 122 external-enabled MacXT tests and 50 CLI
checks pass. This extends an existing instruction, not a new opcode, and adds
no machine-specific CPU behavior.

The 150-million-instruction diagnostic still reports target 1/LUN 0 pending
and two returning timeout callbacks. NeXTSTEP boot remains unverified; no
boot improvement or custom guest display support is claimed. Metal is unchanged.

### Shared CPU update (cycle 43)

M68K commit `6dc2ae0` corrects MC68040 floating-point branch T0 tracing:
FBcc traces when taken even when its target equals fall-through, and FDBcc
traces on every successful completion, including a true predicate or expired
counter. This completes existing instruction behavior; it does not add a new
opcode or machine-specific implementation. Earlier-model behavior is unchanged.
Reference: NXP-hosted MC68040UM section 8.2.6, page 8-10, retrieved this cycle.
Earlier citation markers in the session were invalid; the final retrieval
confirmed the table's FBcc (taken) and FDBcc (always) entries.

Two regressions reproduced 84 issues before the fix; all 241 M68K tests now
pass. Both packages build, and all 122 external-enabled MacXT tests pass.
The boot diagnostic still reports target 1/LUN 0 pending and two returning
timeout callbacks at 150 million instructions. This CPU fix is not demonstrated
to be the boot blocker. Metal and custom guest display modes are unchanged.

### Current boot investigation (cycle 42)

The 150-million-instruction diagnostic now checks the outer wait as well as the
returning event-counter delay. Late samples show the pending flag still set for
SCSI target 1, LUN 0; the controller timeout callback at `$0408A654` was called
and returned twice after 140 million instructions. At its first sampled entry,
no board interrupt was pending and ESP status was `$03`.

Temporary selection tracing observed INQUIRY selections for absent IDs 1–6,
then TEST UNIT READY for absent ID 1. That tracing and guest binary dumps were
removed; the bounded regression remains in `Tests/MacXTTests/DiskBootTests.swift`.
Why the request stays pending after timeout handling is not yet established.
This is a diagnostic improvement, not a boot fix. No M68K instructions, Metal
rendering, or guest display modes changed in this cycle.

## Build and run

Requires macOS 14+, Swift 6 and Metal. The three processors are not in this repository:
Swift Package Manager fetches the published packages
[M68K](https://github.com/AgentiLoop/M68K) (1.3.3 or later),
[I860](https://github.com/AgentiLoop/I860) (2.0.0 or later) and
[DSP56003](https://github.com/AgentiLoop/DSP56003), each under the MIT
License, at the versions pinned in `Package.resolved`. Older sections below that cite
`../M68K/...` paths refer to files of the M68K package.

```sh
swift build
swift test
python3 Scripts/test-probe.py
swift run MacXT
swift run MacXT --probe-rom "$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" --cpu 68040
swift run MacXT --probe-rom "$HOME/Downloads/NeXTROMS/68030/Rev_1.2.BIN" --cpu 68030
swift run MacXT --probe-rom "$HOME/Downloads/NeXTROMS/68030/Rev_1.2.BIN" --cpu 68030 --probe-limit 100000000
swift run MacXT --probe-rom "$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" --cpu 68040 --probe-limit 100000000 --scsi-disk "$HOME/Downloads/NeXTSTEP33/user.iso"
```

Select the CPU before loading a ROM. Run executes bounded diagnostic instruction batches;
Pause, Step and Reset are available. Reset retains RAM. Probe mode defaults to 100,000
instructions; `--probe-limit` accepts 1 through 100,000,000. Exit codes: 0 for CPU STOP
(not proof of boot), 1 for load/option errors, 2 for execution errors, and 3 for an
incomplete probe at the instruction cap. Reports include the final PC and up to 16
last attempted instruction PCs, plus D0–D7, A0–A7 and SR on STOP, cap or execution error.
The Python CLI checks use temporary synthetic ROMs.
Probe-only `--scsi-disk PATH` (512-byte sectors) or `--scsi-cdrom PATH`
(2048-byte sectors) attaches one read-only image at SCSI ID 0. Choose exactly one
option; duplicates, missing paths and invalid images are rejected. Without either
option the bus remains empty. GUI media selection is not implemented.
ROMs and installation media are external user assets and are not bundled or modified.

## Implemented foundation

- Existing M68K library adapters for MC68000, MC68020, MC68030 and MC68040.
  The first two are experimental diagnostic selections, not complete NeXT machine profiles.
- 64/128 KiB ROM loading, reset vectors, ROM alias, 64 MiB RAM and 256 KiB monochrome VRAM.
  A 64 KiB image is zero-padded to the allocated 128 KiB ROM aperture; hardware behavior
  of accesses beyond the short image remains to be verified.
- Big-endian bus access with explicit diagnostics for absent devices and ROM writes.
- 1120×832 two-bit framebuffer with 288-byte scanline stride, rendered through Metal.
- Aspect-correct arbitrary host resizing and presets including 1024×768 and 1920×1080.
  These scale the existing guest framebuffer; **custom guest modes are not implemented**.
- Synthetic instruction tests across all four CPUs, bus/pixel tests, and real offscreen
  Metal rendering/readback tests at 1120×832, 1024×768, 1440×1080 and 1920×1080.

Implementation: `Sources/MacXT/NeXTMachine.swift` (bus and CPU adapters),
`Sources/MacXT/MetalDisplay.swift` (Metal), and `Sources/MacXT/MacXTApp.swift` (host UI/probe).
All NeXT-specific behavior belongs in MacXT. Generic CPU/MMU/FPU fixes belong in M68K;
no machine-specific implementation was added to that library.

## Verified boot blockers

Local ROM probes on December 3, 2026:

- 68040 Rev_2.5_v66: completes 4,742 instructions, then stops at PC `$0100007A`
  on an explicit unsupported SCR2 ROM-overlay control write.
- 68030 Rev_1.2: the default cap ends at PC `$000025AE`, with the last 16 attempts
  cycling through `$000025A8–$000025B8`. Both 10,000,000- and 100,000,000-instruction
  probes reach their caps at PC `$000038B0`, stopped=false, with a final trace
  repeating `$000038AA–$000038B2`. At 10 million, A0=`$049035AC`, A2=`$04FFFFF8`,
  A3=`$04000000`, D5=`$05000000` and D7=1. At 100 million, A0=`$0670182C`,
  A2=`$06FFFFF8`, A3=`$06000000`, D5=`$07000000` and D7=2. These snapshots show
  progress through different memory ranges despite the identical final PC; completion
  of the ROM's overall memory test is not established. The 10-million run returned
  exit 3; the background 100-million run's exit status was not captured.
  The prior failure after 6,042,749 instructions writing `$02012004` is resolved by
  the bounded optical startup subset. Neither cap establishes boot or complete CPU correctness.

`BoardRegisters.swift` implements SCR1 identity, Slot ID zero, and the 68040 BMAP
64-byte register bank with disconnected-Ethernet heartbeat readback. Byte, word and
long accesses preserve big-endian lanes. Machine reset and guest RESET clear BMAP
without clearing RAM/VRAM. The identity assumption is a non-turbo NeXTcube for 68040
and NeXT Computer for 68030; experimental 68000/68020 reuse the latter identity.
This is register storage, not DMA, networking, or memory-timing emulation.

The five memory-timing bytes at `$02006010–$02006014` now retain writes and support
big-endian bus readback. Adjacent addresses remain unmapped. Host and guest RESET
clear these latches without clearing RAM/VRAM. Zero on reset is a deterministic
emulator default, not a verified hardware reset value; memory-cycle timing is absent.

Video-DMA next/limit/start/stop pointers at `$02004180/$02004184/$02004188/$0200418C`
retain aligned 32-bit writes and return stored values. Byte, word, misaligned and
adjacent accesses remain unsupported. Host and guest RESET clear the pointers
(an emulator default); RAM/VRAM are preserved. DMA control, transfers and completion
interrupts are not implemented. Tests exercise all four CPU adapters.

SCR2 at `$0200D000` now latches idle configuration and drives software interrupt
bits 0/1. Interrupt status (`$02007000`) and mask (`$02007800`) support big-endian
access, priority selection and timer-to-level-7 routing. All four CPU adapters
receive pending interrupts, including STOP wake-up; a sustained level 7 is not
repeatedly delivered. Reset clears SCR2/status/mask. Timer event generation is
not implemented. Remote interrupt fails explicitly (the DSP bits and the ROM bit
latch since cycles 48 and 17); configuration readback is not device emulation.

`RTCSerial.swift` implements the old MC68HC68T1's 32-byte RAM subset via SCR2 byte 2:
CE bit 0, clock bit 1 and data bit 2. Falling edges transfer MSB-first command/data
bits; CE low aborts the transaction. Read commands `$00–$1F`, write commands
`$80–$9F`, and bursts within RAM are supported. Completed writes survive host/guest
RESET; partial writes are discarded. RAM starts blank and is not persisted to disk.
This is an explicit emulator default, not factory NVRAM configuration. All diagnostic
profiles currently use this old-chip subset. Calendar, status/control, alarms,
newer RTC chips and burst wrap beyond byte 31 remain explicitly unsupported.

Brightness-register storage at `$02010000–$02010003` retains four independent bytes
with big-endian byte/word/long readback. Adjacent addresses remain unmapped. Host and
guest RESET clear the bytes without clearing RAM/VRAM. Zero on reset is an emulator
assumption; physical register semantics are unverified. This storage does not change
rendered brightness or add guest display modes. Tests exercise all four CPU adapters.

The shared M68K package now includes MC68020 CALLM/RTM for type-$00, option-000
modules (implementation commit `7c8be4a`, documentation `ec60deb`). Type-$01 and
option-100 configurations remain explicit unsupported diagnostics.

The shared package also implements functional BKPT acknowledgement: MC68020/MC68030
execute a bus-supplied replacement opcode without changing code memory; MC68040
notifies the bus with zero and takes the illegal-instruction exception regardless
of response. MC68000 does not acknowledge. The default bus response is no responder;
recursive BKPT replacement remains an explicit diagnostic, and bus-cycle timing is
not modeled. Implementation/tests are committed through `926247e`; API and limitations
are documented through `88937bc` in M68K. References: Motorola M68000PM page 4-53
and MC68040UM section 7.5.2, page 7-35, verified from NXP-hosted manuals.
All 228 M68K tests, 40 MacXT tests (including Metal GPU readback), and 28 synthetic
CLI checks passed. ROM probes have the outcomes reported above; this generic
CPU addition does not establish NeXTSTEP boot or add guest display modes.

Monochrome memory-write functions now combine each two-bit pixel independently.
RAM aliases occupy `$10000000–$1FFFFFFF` in four 64-MiB windows; VRAM aliases
start at `$0C000000/$0D000000/$0E000000/$0F000000`, each bounded to 256 KiB.
The four operations are rounded product, saturated sum, rounded destination times
inverse source, and rounded union. Alias reads return all ones for function zero
and zero for the other functions, not the backing memory contents. Byte/word/long
writes update backing RAM/VRAM, preserved across host and guest RESET.
Exhaustive byte-pair tests, bank/boundary tests, four-CPU execution and Metal readback
cover this functional model. Timing, color/turbo profiles and hardware bus behavior
at aperture-crossing accesses remain unverified.

The optical startup subset at `$02012000–$02012005` assumes both drives disconnected.
Track bytes, sector number (low nibble), encoded sector count and interrupt mask
retain writes. Status has no completion, attention or formatter events; status/mask
writes release the disk interrupt without disturbing other interrupt sources.
Drive reset does not clear these registers; host/guest board RESET clears their
storage as an explicit emulator default. Floppy-select activation is rejected on
all diagnostic profiles (a deliberately restricted subset). Command/formatter
registers, DMA, ECC, media and event generation remain unsupported, not zero stubs.
Five tests cover byte/word/long lanes, all byte values, bounds, interrupt release,
and all four CPU adapters. Implementation `23b8881`, tests `485aec9`.
M68K remains unchanged in this device cycle; no generic CPU defect was demonstrated.

Generic loop regressions in M68K (`Tests/M68KTests/AddressLoopTests.swift`, `98b91c9`)
cover three postincrement long stores followed by CMPA.L/BHI, unsigned comparison
boundaries, and full-width SUBQ.W address-register arithmetic on 68020/68030/68040.
These pass without CPU implementation changes; no generic CPU defect was demonstrated
by this investigation. MacXT register snapshots and the extended probe limit are
covered by four-CPU CLI checks (`9f448fb`).

M68K now delivers missing MC68040 RTE format-error behavior to guest vector 14 rather
than throwing a host `stackFrameNotImplemented` error (`137996f`). The format-$0
exception frame preserves the invalid frame and saves the RTE instruction address.
Regression tests cover every invalid format nibble, ISP/MSP, trace bits, handler
repair/retry and injected host bus failures (`ead0fd6`; documentation `6f79c87`).
This is a generic CPU instruction fix, not a new opcode or NeXT-specific implementation.
NXP's MC68040UM sections 8.2.7, 8.4.1, 8.4.5 and 8.4.6.7 were retrieved and checked:
pages 8-11, 8-21, 8-23 and 8-28. Format $4 is not recognized by MC68040.
The initial regression failed with `stackFrameNotImplemented(format: 4)`; all tests
listed above pass after the fix. Repeated ROM probes still stop at the 68040 overlay
control and the 68030 10-million cap reported above. This defect was reproduced
synthetically, not identified as either ROM's current boot blocker.

Cycle 13 updates the shared M68K package (`980f419`): FNOP, FBcc, FDBcc,
FScc and FTRAPcc now activate MC68881/MC68882 state, while preserving MC68040
null state. This fixes existing instruction behavior, not a new opcode. The model
distinction is documented in MC68040UM section 9.8, page 9-39. Three parameterized
regressions exercise five CPU/FPU configurations, reset/null-restore paths and a
taken trap through guest FSAVE instructions. Before the fix they reported 84 issues;
afterward all 231 M68K tests, 40 MacXT tests (including Metal GPU readback), and
28 CLI checks passed. Both packages build. ROM probes were not rerun this cycle;
no NeXTSTEP boot progress or custom guest mode is claimed.

Next step: investigate completion of the 68030 memory test or ROM-overlay semantics. The BKPT
gap was reproduced with synthetic CPU tests, not identified as a ROM boot blocker.
Do not mask absent hardware with blanket zero reads. Still required: machine profiles,
device interrupt sources/timers/RTC, DMA, SCSI/CD
and disk media, keyboard/mouse, serial, remaining board devices, boot-path CPU/MMU/FPU
validation, timing, and NeXTSTEP 3.3 installation/boot. The images in
`~/Downloads/NeXTSTEP33` have not been attached or altered. A visible UI launch has not
been manually verified; the Metal pipeline is verified by GPU readback tests.

## Hardware reference

Register addresses and interrupt bit levels were cross-checked with NetBSD
`sys/arch/next68k/include/cpu.h` (lines 126–223). The memory map, the startup registers
(slot ID, SCR1, BMAP lanes, heartbeat and reset), SCR2 and the software interrupts,
status-register writability, memory-timing readback, the video DMA pointers, the RTC
serial RAM, the memory-write functions (address apertures, pixel truth tables, alias
behavior) and the optical startup registers are functional models that are not
verified against NeXT hardware documentation; bus-cycle and access-width fidelity,
hardware reset values, physical bus timing and factory NVRAM contents remain
unverified. Aligned-long-only access to the video DMA pointers is the current
supported subset, not a claim that every other read width faults on hardware. MacXT
rejects RTC serial bursts past byte 31.
Cycle 14 updates shared M68K CAS/CAS2 failure behavior (implementation `84ce71d`,
regressions `7e7bacc`). MC68040 failed comparisons now issue the terminating write:
CAS writes back its operand; CAS2 writes back the second operand read. Earlier
CPU models retain their existing behavior. This completes existing instructions,
not new opcodes or NeXT-specific code. Reference: NXP-hosted MC68040UM section
7.4.5, page 7-26 (PDF page index 167), retrieved during this cycle.
Three bus-observation tests reproduced 15 issues before the fix and pass afterward,
covering widths, comparison outcomes, model differences and host-write-fault rollback.
Both packages build; 234 M68K tests, 40 MacXT tests (including Metal readback),
and 28 CLI checks pass. ROM probes were not rerun; no boot advancement is claimed.
This change does not implement physical LOCK/LOCKE timing or multiprocessor arbitration.

Cycle 15 updates shared M68K integer branch tracing (`4bce3ef`, regressions
`debf51d`). Bcc and DBcc now decide T0 tracing from the branch condition and
counter, not whether the resulting PC differs from fall-through. Two regressions
cover MC68020/030/040, taken/not-taken paths, counter expiration, T0/T1/off and
trace-frame contents. They reproduced 72 issues before the fix and pass afterward.
Both packages build; 236 M68K tests, 40 MacXT tests including Metal readback, and
28 CLI checks pass. Reference: MC68040UM section 8.2.6, page 8-10 (PDF index 222),
retrieved from NXP during final verification. This completes existing instruction
behavior, not new opcodes or machine-specific code. ROM probes were not rerun;
boot and custom guest modes remain unverified. Other trace instruction classes
were not changed or comprehensively audited in this cycle.

Cycle 16 completes MC68040 integer synchronization T0 tracing in shared M68K
(`c7838df`, regressions `5f3cd28`, corrected older NOP expectation `a61d4f0`).
NOP, STOP, MOVE USP, MOVEC, MOVES, CAS/CAS2, CINV/CPUSH, PFLUSH and PTEST now
trigger the trace exception after successful execution with T0 set. The change is
68040-only; privilege violations still suppress tracing. Tests exercise step/run,
trace frames, instruction effects, STOP wakeup, and unchanged earlier-model behavior.
Three regressions reproduced 378 issues before the fix; all 239 M68K tests now
pass, along with both builds, 40 MacXT tests including Metal readback and 28 CLI
checks. Correction (cycle 17): the NXP manual retrieval claimed for cycles 12–16
has no surviving tool evidence; treat those page references as unverified.
This completes existing instruction
behavior, not new opcodes. FPU trace classes remain outside this step. ROM probes
were not rerun; this does not establish NeXTSTEP boot or custom guest modes.

Cycle 17 (`08b528b`) latches SCR2 byte 3 bit `$80` (non-Turbo "ROM"/local-only)
instead of faulting: the bit only latches a local-only flag and ROM mapping never
changes. This is not verified against hardware documentation. DSP memory enable
(`$20`) still faults, as no DSP is modeled. Rev 2.5 v66 on the 68040 now
runs 4,783 instructions (was 4,742) and stops at PC `$01000150` on an unimplemented
write to `$02106010`. The 68030 Rev 1.2 probe still reaches the 10-million-instruction
cap at `$000038B0`. The ROM does not boot yet.

Cycle 18 (`95bf846`) mirrors the 128 KiB device bank at `$02100000` for the 68040
profile, so `$02100000`–`$0211FFFF` reaches the same board registers and video-DMA
pointers as `$02000000`–`$0201FFFF`. The mirror is mapped on every machine except the
68030 NeXT Computer, and device addresses decode 17 bits.
BMAP and addresses past the bank remain unmapped through the mirror; the 68000,
68020 and 68030 profiles have no mirror. Rev 2.5 v66 on the 68040 now runs
9,511,973 instructions (was 4,783) and stops at PC `$01001CA4` on a read of
`$02020000`, the NBIC. The
likely next step is delivering guest bus errors for unmapped addresses. Shared
M68K already raises vector 2 when the bus throws `M68KAccessFault`. The 68030 probe
is unchanged (10-million cap at `$000038B0`). NeXTSTEP still does not boot.

Cycle 19 (`8bf8a1d`, `c8e8369`) adds guest bus errors and the cube NBIC. A new
`NeXTBusError` conforms to shared M68K's `M68KAccessFault`, so the CPU library
takes the bus-error exception (vector 2) instead of the host halting. Modeled:
the NBIC at `$02020000`, where control
bytes 0–3 can be read and written, bytes 4–7 write the ID and bus-error on read,
and the rest of the 64 KiB bus-errors (mapped on every
non-Station machine, and every MacXT profile reports a
cube in SCR1). The CPU-board slot registers are at `$F0FFFFE8`–`$F0FFFFFF`
(interrupt status, mask, ID). Empty NextBus slots `$F1`–`$FF`
and board spaces `$20000000`–`$7FFFFFFF` bus-error.
No NextBus board (NeXTdimension) is modeled. Other unmapped addresses
still halt the host for diagnosis. Rev 2.5 v66 on the 68040 now runs 46,040,844
instructions, including the RAM-clearing loop, in about 44 s. It stops at PC
`$01008E66` reading `$0200E002`, the keyboard/mouse/sound monitor interface. The
68030 probe is unchanged. NeXTSTEP still does not boot.

An exhaustive decode sweep this cycle (all 65,536 opcodes on the MC68040 and on the
MC68030 with an MC68882, plus all FPU command words) found no valid instruction
that shared M68K rejects. Every rejected opcode was invalid for that CPU, so no CPU
instructions were missing to add.

Cycle 20 (`8252ec0`) adds the keyboard/mouse/sound monitor interface (KMS) at
`$0200E000`. Its 16 bytes repeat through `$0200EFFF` and, on the 68040, through the
`$0210E000` mirror. It models chip revision 0, for non-Turbo
boards:
- Status and control bytes, the command and data registers, and the received
  keyboard/mouse record at `$0200E008`.
- Loopback, and the reset and poll-mask commands.
- Keyboard/mouse register commands, answered with version or
  "no response" records.
- Keyboard/mouse, sound-overrun and NMI interrupt bits.

At that cycle no host keyboard or mouse was connected (a keyboard arrived in cycle 49),
and analog sound out and volume logic halted the host (accepted since cycle 48).
Enabling sound output or input, CODEC input and the keyboard-reset key combination
still halt the host as unimplemented. Rev 2.5 v66 on the 68040 now runs 47,993,894 instructions and
stops at PC `$01003214` reading `$02118001`. That is the 68040 mirror of the Z8530
SCC channel A control register at `$02018001`, the next
blocker. The 68030 probe is unchanged. NeXTSTEP still does not boot.

Cycle 21 (`f533ee9`) adds a Z8530 SCC register subset at `$02018000` (channel B/A
control, B/A data, clock select; repeating every `$200` bytes through `$02019FFF`,
and through the `$02118000` mirror on the 68040): register-pointer access, reset
values, channel and hardware resets, RR3 pending bits with the level-5 SCC interrupt
(status bit `$00020000`), the interrupt vector with status, and local loopback.
Transmitted bytes otherwise go nowhere; sends complete immediately.
DMA request mode halts the host as unimplemented; the RAMDAC at
`$02018100` is not modeled. Rev 2.5 v66 on the 68040 now runs 47,997,122 instructions
and stops at PC `$0100338C` reading `$02114108`, the mirror of the DMA controller's
Ethernet-transmit saved-start register, the next blocker.
The 68030 probe is unchanged. NeXTSTEP still does not boot.

Cycle 22 (`551b98e`, `4f24ea2`) corrects last cycle's diagnosis. The `$02100000`
mirror folds `$02114108` onto `$02014108`, which is the floppy control/status
register, not the DMA controller. Two changes:
- **DMA controller registers**.
  There are twelve channels. Each has a CSR at `$02000000`+base, and
  next/limit/start/stop pointers (plus saved and init registers on some
  channels) at `$02004000`+base. Address bit 12 is ignored, and access is 32-bit only.
  - CSR commands: reset, set enable, single update and clear complete. A CSR write
    without COMPLETE releases the channel's interrupt bit.
  - No transfers run. Enabling a memory-to-memory transfer halts the host as
    unimplemented.
  - This replaces the old video-pointer-only storage. A board reset now clears only
    the CSRs and keeps the pointers, so the video DMA
    test was updated.
- **Floppy control/status register** at `$02014108` (decode mask `$1E12F`),
  with no drive connected. It reads `$04`
  ("no drive") on the 68040 cube and `$00` on the 68030 Computer. Control writes are
  accepted. The 82077 registers bus-error on the 68030 Computer and are not modeled
  on the 68040.

Rev 2.5 v66 on the 68040 now stops at PC `$01003394`, after 47,997,123 instructions,
on a write to `$02114020`. That is the mirror of the SCSI DMA control register
`$02014020`, next to the NCR53C90 SCSI controller, and it is
the next blocker. The 68030 probe is unchanged. NeXTSTEP still does not boot.

Cycle 23 (`e1d2214`) adds the **NCR53C90/53C90A SCSI controller** registers at
`$02014000`–`$0201400F` and the SCSI DMA control/FIFO status bytes at
`$02014020`/`$02014021` (decode mask `$1E12F`). The SCSI bus is empty, so every selection times out
with a disconnect interrupt (status bit `$1000`, level 3).
- Modeled: the transfer counter, the 16-byte FIFO, and the dual-ranked command
  register. A chip reset blocks further commands until a NOP.
- Commands: NOP, flush, chip reset, bus reset (unless configuration bit `$40` is set),
  select with or without ATN, and enable selection. Initiator and target commands are
  illegal while disconnected.
- The DMA control reset bit resets the chip, and the interrupt-enable bit gates the
  interrupt. Configuration 2 reads `$00` (old chip) on the 68030 Computer and reads
  back the last write on the 68040.
- Interrupts are raised at once. Reselection,
  select-with-ATN-and-stop and disable selection halt as unimplemented.

Rev 2.5 v66 on the 68040 now runs 48,027,941 instructions and stops at PC
`$01007D42`, writing `$02106006`. That is the mirror of `$02006006`, the Ethernet
controller reset register, and it is the next blocker.
NeXTSTEP still does not boot.

Cycle 24 (`30ec8ff`) adds the non-Turbo **Ethernet controller** registers at
`$02006000`–`$0200600F` (decode mask `$1F01F`, so they repeat every `$20` bytes). The model covers
transmit/receive status (write-one-to-clear), masks, modes, the reset register, the
six-byte node ID and the zero TDR counter. Transmit and receive interrupts
(`$400`/`$200`, level 3) follow status AND mask. A reset leaves the transmitter
ready. No network is attached, and no packets move.

Rev 2.5 v66 on the 68040 no longer halts on an unimplemented device: it reaches the
100,000,000-instruction cap at PC `$01007FFE`. It is polling the Ethernet-transmit
DMA CSR (`$02000110`) for COMPLETE, and BMAP `$020C0034` bit 29. Each poll has a
999,999-iteration timeout, then the ROM retries. DMA transfers are not modeled yet,
so the transmit never completes; that is the next blocker. NeXTSTEP still does not
boot.

Cycle 25 (`4e944d8`) makes **Ethernet DMA move data**.
- Out of reset, the controller runs an I/O pass every 500 µs, or every 40 µs while
  receiving. Device time is counted as about 5 instructions per µs, a rough 25 MHz
  approximation.
- The transmit channel reads main memory up to its limit. A limit flagged
  end-of-packet sends the frame, minus 15 trailing buffer bytes.
- With loopback on (transmit-mode bit 1 clear, and on the 68040 the thin-wire
  transceiver selected in BMAP), the frame passes the receive address filter. The
  receive channel writes it to memory, padded to at least 64 bytes with CRC space,
  then raises packet-OK and transmitted-packet-received.
- Without loopback the transmit reports 16 collisions. There is no external network.
- Channel COMPLETE, chaining and the DMA interrupts (`$10000000`/`$08000000`) work.
  Non-RAM addresses set the bus-exception bit.
- BMAP `$020C0034` now reads with ILBC (bit 28) clear. Writing bits 31 and 28 together
  selects twisted pair.

Rev 2.5 v66 on the 68040 now passes the Ethernet test and stops after 48,142,315
instructions at PC `$010038AC`, writing `$02112010`. That is the mirror of the
optical-disk controller flag register `$02012010`, and it
is the next blocker. NeXTSTEP still does not boot.

> Removed on 2026-12-13: MacXT no longer supports optical disks. The `NeXTOpticalController`
> and `OpticalECC` modules and the DMA optical data path are gone; the controller's addresses
> read 0 and ignore writes. NeXTSTEP 3.3 and OPENSTEP 4.2 boot to the same Workspace screen.
> The history below is kept for reference.
>
> The controller came back on 2026-12-18, and on 2026-12-22 the NeXTcube got its drive, if it is
> asked for: `Packages/MacXTBoard/NeXTOpticalController/CLEANROOM_SPEC.md`.

Cycle 26 (`abddb3f`, `5fad291`) completes the **optical storage processor**
registers at `$02012000`–`$02012016` (`Optical.swift`). They repeat every `$20` bytes,
and no drive is connected.
- Modeled: formatter CSR1/CSR2, drive command/status, error status, ECC count,
  init/format/mark, and flags 0–6. Drive commands are ignored, and Read Status
  returns 0.
- The two-buffer **ECC engine** fills, corrects,
  drains and repeats blocks. It moves data through the optical DMA channel, which
  has a 16-byte burst FIFO and handles INITBUF, COMPLETE and chaining.
- ECC uses a cross-interleaved **Reed-Solomon (36,32)** code over GF(2^8)
  (polynomial `$11D`, roots 1, 2, 4, 8; since 24 December 2026 those of Standard ECMA-153).
  The decoder is an independent Peterson decoder that corrects up to two errors per
  codeword.
- ECC steps run about 50 instructions apart, an approximation of a
  250-cycle delay. ECC-done and data-error raise the optical interrupt (`$2000`)
  through the mask.

Rev 2.5 v66 on the 68040 passes the optical ECC self-test. It now stops after
48,144,101 instructions at PC `$0100781A` on RTC command `$30`, a read of the
MC68HC68T1 status register. That clock and calendar register block
is the next blocker. NeXTSTEP still does not boot.

Cycle 27 (`304574c`, `834a919`, `a585861`, `f684470`) adds the clock and timer devices.
- The **MC68HC68T1 clock** (`RTCSerial.swift`) now models time,
  alarm, status, clock control and interrupt control. Its time is host UTC plus a
  guest-set offset, and the year is in decade-overflow form (2026 reads
  `$C6`). Bursts wrap from `$1F` to `$00` and from `$32` to `$20`. Powering down
  stops the probe.
- The **hardclock** (`Hardclock.swift`, `$02016000`) is a 16-bit microsecond
  periodic timer that drives interrupt bit 29.
- The **event counter** (`$0201A000`) is a 20-bit microsecond count, latched by
  reading byte 0 and restarted by writing it.
- **Device time** is now counted in 25 MHz CPU clocks (`M68KClock.mhz25`) at an
  assumed 4 clocks per instruction. The ROM's own `delay(1000)` must last
  899–1100 µs (`$01003C7E`), and its `DBF` loop runs 6.25 iterations per µs, which
  puts a `DBF` at about 4 clocks. The old fixed rate of 5 instructions per µs failed
  this check with error code `$D2`. The optical ECC step is now exactly
  250 clocks.

With these, Rev 2.5 v66 on the 68040 prints **"System test passed."** It then reads
its boot command and, because NVRAM is blank, prints **"Requesting BOOTP
information"** and polls Ethernet transmit until the 100-million-instruction cap.
Next is a default NVRAM (boot from SCSI disk) and a SCSI disk
for the NeXTSTEP 3.3 image.
Cycle 28 (`9326cfb`, `23db0e1`, `8c39670`, `608a84c`, `7ad4d84`) initializes
**checksummed NVRAM for SCSI boot** at machine creation. The layout:
ROM Ethernet identity, four
16 MiB page-mode banks, old RTC, slot-zero console, brightness 61, and `sd` as the
NUL-terminated boot command. Verbose power-on and extended SCSI tests remain on.
These are explicit emulator defaults, not persistent NVRAM storage. Guest writes
survive a machine reset; a newly created machine starts with the defaults again.

The opt-in `nvramROMBootDiagnostic` test intercepts v66 ROM printf calls without
changing ROM instructions. With Rev 2.5 v66 / 68040 it observed:
- No uninitialized-NVRAM warning; **"System test passed."** at 50,446,758 instructions.
- **Boot command `sd`** at 50,506,336, with no BOOTP request.
- **"no SCSI disk"** at 76,284,309, then **`NeXT>`** at 76,319,341.

The regression is enabled with `MACXT_DIAG_ROM=/path/to/Rev_2.5_v66.BIN swift test
--filter nvramROMBootDiagnostic`; no ROM is bundled. NVRAM unit tests cover checksum
carry, byte layout and SCR2 read/write/reset on all four CPU adapters. M68K was not
changed this cycle: no new generic CPU defect was demonstrated. Earlier opcode
coverage results do not establish complete extension-word semantics, exception,
MMU/FPU or timing correctness.

Next is SCSI target/image support. The supplied NeXTSTEP33 folder contains
`user.iso`, `developer.iso` and `3.3_Moto_Boot_Disk.img`; none is attached or modified
by this change. NeXTSTEP still does not boot.

Cycle 29 adds a **read-only SCSI image command target** (`SCSITarget.swift`), not
an attached controller device yet. It supports TEST UNIT READY, standard INQUIRY,
READ CAPACITY(10), READ(6), READ(10), and fixed-format REQUEST SENSE. WRITE(6/10)
returns DATA PROTECT; unsupported commands, invalid fields/LUNs and out-of-range
reads return CHECK CONDITION. Disk images use 512-byte sectors and CD-ROM images
2048-byte sectors. Images must be nonempty and aligned to their selected sector size.
No host file writes are performed. This deliberately bounded command subset omits
MODE SENSE, START/STOP, writable media, transport phases and timing.

The command fields and status codes are not verified against a drive's documentation.
This target's sense reply is 18 bytes and REQUEST SENSE consumes pending sense.
Its SCSI-1 zero allocation default returns four bytes.

Six new tests cover synthetic images, CDB validation, allocation lengths, count-zero
semantics, last-sector/overflow boundaries, sense reset, write protection and file
readback. With `MACXT_SCSI_MEDIA=/path/to/NeXTSTEP33 swift test --filter scsi`, the
optional external-media test checked blocks 0, 16 and the last block against direct
file reads for both supplied images:
- `user.iso`: 182,652 blocks of 2,048 bytes.
- `developer.iso`: 196,988 blocks of 2,048 bytes.
Both begin with `dlV3`; offset 32,768 begins `FE ED FA CE`, not an ISO9660 PVD.
The media were read without mounting or modifying them.

**Cycle 29 integration boundary (superseded below):** ESP had no attached target,
so that cycle did not change ROM boot behavior. M68K was not changed: this supplies
machine I/O, not a demonstrated missing CPU instruction.

### Cycle 30 — ESP PIO target attachment

An optional `scsiTarget` initializer argument now connects a read-only image at
SCSI ID 0 through `NeXTMachine`, `NeXTBus` and `BoardRegisters` to ESP. The default
remains an empty bus; the GUI and CLI do not yet offer media selection. Initiator
ID 0 cannot select itself. The PIO subset implements selection with/without ATN,
IDENTIFY LUN handling, one-byte DATA IN transfers, status plus COMMAND COMPLETE,
message acceptance/disconnection, and interrupt acknowledgement/command queuing.
Reset discards the active reply without detaching the image; bus and machine
reset also clear pending target sense. DMA transfer commands explicitly throw.

The model of selection, PIO transfer, completion and message acceptance is not verified
for hardware conformance. MacXT raises interrupts immediately and explicitly
reports bus service for each PIO byte. Full FIFO transfers and invalid phases
report illegal-command errors rather than corrupting or silently consuming data;
unsupported IDENTIFY messages stop with a diagnostic. Bus reset also flushes the
FIFO here. These are bounded emulator behaviors, not a claim of exact parity.

`ESPTargetTests.swift` covers mapped-register reads on all four CPU adapters,
68040 register mirroring, interrupts, command queuing, FIFO capacity, status/sense,
IDENTIFY LUNs, absent/self IDs and reset retention. With `MACXT_SCSI_MEDIA` set,
blocks 0, 16 and the final block of both supplied images matched direct file reads
through the ESP PIO path. Images are only opened for reading.

The opt-in `espTargetROMDiagnostic` takes both `MACXT_DIAG_ROM` and
`MACXT_SCSI_MEDIA`. With the supplied v66 ROM and `user.iso` attached as a CD-ROM,
it stopped at **63,202,769 instructions**, **PC $0100AC88**, on unsupported ESP
**$90 (DMA transfer information)**. The test asserts this current boundary, not
successful boot. A subsequent full-suite run reached the same PC/command at
63,559,288 instructions; the instruction count is not invariant. Update the test
when DMA support advances beyond that command. The full suite passed all 94 tests
with both external-ROM diagnostics and media tests enabled; all 28 CLI checks
also passed.

Next: implement SCSI DMA and explicit GUI/CLI media attachment, then repeat the
ROM probe. NeXTSTEP has not booted. Writable storage, host input and custom guest
display modes remain unfinished. No M68K source was changed in this cycle: the
measured blocker is MacXT's ESP DMA command, not a demonstrated CPU instruction
failure. The package dependency is `../M68K`, not `../M64K`. CPU semantic coverage
beyond the observed execution path is not established by this test.

### Cycle 31 — SCSI receive DMA

ESP `$90` DATA IN now feeds the SCSI DMA channel through bounded 16-byte bursts.
The channel implements longword RAM writes, residual staging, explicit one-word
flush with zero padding, initial-pointer offsets, single-update chaining, limit
completion and bus-exception interrupts. ESP count exhaustion and early target
phase changes generate separate controller interrupts. A DMA-bit command with
board DMA mode disabled instead fills the CPU-visible ESP FIFO; prefetched bytes
can subsequently drain to DMA without consuming the count twice. This distinction
was required by the observed ROM path.

This is not hardware validation. Transfers
run once per instruction, not at measured hardware timing; flush is deferred to
the next bus tick. Controller CSR direction gates receive DMA. Full board direction
semantics, floppy DMA arbitration, DATA OUT and DMA command selection remain
outside this implementation. Alignment beyond word-aligned next/16-byte limit
remains an explicit diagnostic. Only main RAM is a DMA destination.

Seven new DMA tests cover all four CPU adapters, mirrored registers, count zero
(65,536 bytes), partial count, early phase changes, residual flushes/padding,
chaining, direction gating, reset, alignment/bus exceptions, FIFO fallback and
prefetched-byte draining. First, block-16 and final sectors of both supplied images
matched direct file reads through mapped DMA registers. Original media were opened
read-only. Build passed; the full suite reported **101 tests passed** with both
external-ROM diagnostics and media tests enabled; all **28 CLI checks passed**.

The v66 ROM no longer stops on `$90`. Its first observed counted transfer advanced
the DMA next pointer from **$07FFC190 to $07FFC1B0** and reached ESP status **$83**
(interrupt/status phase, residual count). However, it still printed **"no SCSI
disk"** at 82,216,984 instructions, then **"NeXT>"** at 82,252,016 in the full-suite
run. The 100-million-instruction probe ended at **PC $010024F0**. Counts vary across
runs. The diagnostic checks transfer progress, not DMA channel-limit completion
or successful OS boot. **NeXTSTEP has not booted.**

Next investigate the ROM's disk-acceptance path and exact command/reply/residual
handling; do not assume that removing the `$90` exception fixes disk discovery.
GUI/CLI media attachment, writable storage, host input and custom guest modes
remain unfinished. M68K was not changed this cycle and remains clean at `369b45f`:
no generic CPU defect was demonstrated by these tests. CPU correctness beyond
tested execution paths is not established.

### Cycle 32 — Explicit probe media and ROM disk discovery

The probe now accepts explicit disk or CD-ROM presentation without changing the
image (`fca85bc`). Synthetic CLI checks exercise guest SCSI selection on all four
CPU models, both media types, paths containing spaces, absent media, invalid sizes,
missing/duplicate/conflicting options and preservation of the source image
(`ed65473`). **All 50 CLI checks passed**, and `swift build` passed.

The actual v66 ROM regression now runs twice with the supplied `user.iso`: once
as a CD-ROM and once as a disk (`6b0ce35`). It captures the first INQUIRY response
byte at PC **$0100AF7C** and checks the resulting discovery path:
- CD-ROM reports type **5**. The ROM prints **"no SCSI disk"** and returns to
  **"NeXT>"**. In the full-suite run those messages appeared at 81,909,472 and
  81,944,504 instructions; the 100-million cap ended at **PC $010024F0**.
- Disk reports type **0**. The ROM prints **"booting SCSI target"**, does not print
  "no SCSI disk", and begins executing in main RAM. The full-suite run reached
  the 100-million cap at **PC $043800F6**. Final PCs and counts vary across runs.

This establishes disk discovery and a RAM execution handoff, **not successful
NeXTSTEP boot**. Explicit disk presentation is a diagnostic choice, not a claim
that CD-ROM handling is complete or that the image has been installed.

With `MACXT_DIAG_ROM` pointing to `68040/Rev_2.5_v66.BIN` and `MACXT_SCSI_MEDIA`
pointing to the supplied `NeXTSTEP33` directory, the full `swift test` run passed
**101 tests**, including both cases of `espTargetROMDiagnostic`, in 167.822 seconds.
Unexpected execution exceptions now fail that diagnostic instead of merely being
printed. External assets remain read-only and are not bundled.

Next investigate execution after the RAM handoff. GUI attachment, writable storage,
host input and custom guest display modes remain unfinished. **No M68K instructions
were added or changed this cycle**: this work demonstrated a ROM media-type
distinction, not a new generic CPU defect. Metal rendering and host resizing are
unchanged; host size presets still do not provide custom guest resolutions.

### Cycle 33 — Bootloader transfer padding

Extended disk execution reproduced a controller failure beyond the ROM handoff:
the loader issued ESP **$98 (DMA transfer pad)** after receiving 7,240 bytes of a
READ(10). The controller returned illegal-command interrupt **$40**, and the loader
printed **"software error"** and retried. Its repeated PCs near `$04382D90` were
event-counter reads in a delay routine, not evidence of a missing CPU instruction.

`9376ba6` implements DATA IN transfer padding: discard remaining target bytes up
to the programmed count or status-phase transition, preserve FIFO/DMA memory,
update residual count/terminal-count status, and raise bus service. Zero programmed
count encodes 65,536 bytes through the existing DMA-command counter load. Other
phases remain illegal; DATA OUT padding is not implemented. Completion is immediate,
not hardware-timed. This is not hardware validation.

Regression `b009c4e` covers the 7,240-byte DMA prefix and discarded 440-byte tail
on all four CPU adapters, untouched sentinel memory and DMA pointer, residual
72-byte count, FIFO preservation, status/message completion, 65,536-byte zero count,
invalid phases and reset. `b955156` adds an opt-in extended disk-boot diagnostic:

```sh
MACXT_BOOT_DIAG=1 \
MACXT_DIAG_ROM="$HOME/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN" \
MACXT_SCSI_MEDIA="$HOME/Downloads/NeXTSTEP33" \
swift test --filter diskBootExecutionDiagnostic
```

The supplied loader now prints **"Booting from SCSI target %d lun %d"**, advances
into lower RAM, and stops at **PC $0400183C**, reading unmapped **$02014100**.
The full-suite run reached this boundary after **111,622,688 instructions**;
counts vary. The test requires this exact read/PC boundary and rejects the prior
SCSI error path. It does not treat hitting its 150-million-instruction cap as success.
This is further boot-path execution, **not verified NeXTSTEP boot**.

Build passed; **104 tests passed** with all external-media/ROM/extended-boot options
enabled, and **50 CLI checks passed**. Original media remain read-only. No generic
M68K implementation was changed: the reproduced failure was an ESP device command.
Next investigate the floppy register read at `$02014100`; GUI attachment, writable
storage, host input and custom guest resolutions remain unfinished. Metal is unchanged.

### Cycle 34 — Disconnected floppy register probe

Implemented cold 82077 reads on the non-turbo 68040 board (`f12b51d`, `cbfe63d`):
status A/B, DOR, main status, digital input and reserved identity bytes. Empty FIFO
reads return zero and set ready status. That status survives controller and machine
reset; 68000/020/030 diagnostic boards still bus-error on the absent controller.
All controller writes remain explicitly unsupported; this is not a floppy command,
interrupt, DMA or media implementation. No floppy image is attached.

These behaviors are not checked against physical hardware.

Tests (`4774865`, `53f8094`) cover registers, aliases, multi-byte reads, repeated
empty FIFO reads, reset preservation and unsupported writes. The extended boot
regression (`668fe9f`) now passes the former reads at `$02014100` and `$02014105`,
and requires the next measured boundary: **write $02014102 (DOR), PC $04019A02**.
The full run reached it at **111,499,862 instructions**; counts vary. This diagnostic
still rejects unexpected errors, early STOP and exhaustion of its 150-million cap.
**NeXTSTEP boot is not verified.** Next implement bounded DOR/reset behavior.

Build passed; **105 tests passed** with external ROM/media/boot diagnostics enabled
in 193.091 seconds, and **50 CLI checks passed**. No supplied assets were written.
**No M68K instructions were added or changed this cycle**: the observed blocker is
floppy-device access. The sibling package remains clean at `369b45f`; this does not
establish complete CPU semantics. Metal and custom guest resolutions are unchanged.
GUI attachment, writable storage, host input and custom guest modes remain unfinished.

### Cycle 35 — Disconnected floppy DOR/reset

`5235712` adds DOR readback (motor bits clear without drives), reset-edge handling,
a one-shot poll interrupt after 1,000,000 emulated microseconds, SRA interrupt
status and empty-FIFO acknowledgement. External and machine reset clear DOR,
release the interrupt and cancel pending polling while preserving MSR. Timing uses
the existing instruction-derived device clock, not cycle-accurate hardware timing.
`6672d2c` tests the deadline, non-reset writes, cancellation, masking, acknowledgement,
aliases, reset preservation and absent-controller errors.

This is not hardware validation. Command execution, data-rate selection and floppy
DMA/media remain absent.

The disk diagnostic (`1c914ac`) passes the earlier DOR-write boundary and now
requires **write $02014104, PC $040819C4** (data-rate select). The full run reached
this boundary after **111,595,904 instructions**; counts vary. **NeXTSTEP boot is
not verified.** Build passed; **107 tests passed** with external ROM/media/boot
diagnostics in 168.349 seconds, and **50 CLI checks passed**.

**No M68K instructions changed this cycle.** The reproduced blocker is a device
register, not a demonstrated generic CPU defect. The sibling remains clean at
`369b45f`; this does not establish complete CPU correctness. Metal and guest display
modes were not changed. Next investigate data-rate-select/reset behavior; GUI media
attachment, writable storage, input and custom guest resolutions remain unfinished.

### Cycle 36 — Disconnected floppy DSR/software reset

`9d64ae9` accepts DSR writes at `$02014104`. Bit `$80` restarts the delayed
reset-poll interrupt on every write, releases an asserted interrupt and sets MSR
ready without changing DOR. Non-reset writes leave polling and interrupt state
unchanged; reads still return MSR. Rate/precompensation and power-down effects are
not modeled; no floppy media is attached. `c105320` adds regressions for repeated
reset writes, exact deadlines, acknowledgement, cancellation, aliases and DOR
preservation, including software reset while DOR reset is asserted.

This is not hardware validation.

The extended disk regression (`fac0bd7`) now passes DSR initialization and reaches
**write $02014107, PC $040819C8** (configuration control), after **111,630,011
instructions** in the full run. Counts vary. **NeXTSTEP boot remains unverified.**
Build and diff check passed; **109 tests passed** with external ROM/media/boot
diagnostics in 174.189 seconds; **50 CLI checks passed**.

No M68K instructions were added or changed: this step addressed a reproduced device
access, not a generic CPU defect. Direct sibling status was clean at `369b45f`;
complete CPU correctness is not established. Next address configuration control.
Floppy commands/DMA/media, GUI attachment, writable storage, host input and custom
guest resolutions remain unfinished. Metal rendering was not changed this cycle.

### Cycle 37 — Disconnected floppy configuration control

`709b274` accepts CCR writes at `$02014107` on the disconnected 68040 controller.
Reads remain DIR, not CCR; writes do not reset the controller, acknowledge IRQs or
change pending poll deadlines. No rate-dependent transfer or CCR latch is modeled
without a drive. `a067cc6` tests aliases, read-register isolation, bit-7 reset
isolation and interrupt/deadline preservation; absent-controller errors remain.

This is not hardware validation.

The disk diagnostic (`12fc127`) now passes CCR initialization and reaches
**write $02014105, PC $04081E44** (floppy FIFO command), after **111,114,802
instructions** in the full run. Counts vary. **NeXTSTEP boot is not verified.**
Build and diff check passed; **110 external-enabled tests passed** in 186.948
seconds and **50 CLI checks passed**. A test insertion tool malformed two
declarations; the compiler caught this and the declarations were repaired before
the successful test run.

**No M68K CPU instructions were added or changed this cycle.** The observed
blocker was a device-register write, not a demonstrated CPU defect; direct sibling
status was clean at `369b45f`. CPU completeness is not established. Next investigate
the FIFO command at the measured boundary. Floppy commands/DMA/media, GUI media
attachment, writable storage, input and custom guest resolutions remain unfinished;
Metal rendering was unchanged. No parity folders were supplied.

### Cycle 38 — Disconnected floppy CONFIGURE

`340e155` captured opcode `$1142` and D2=`$13` at the FIFO-write boundary.
`4577a66` adds bounded CONFIGURE framing: three parameter bytes, ready status,
no result phase, and cancellation of a pending reset poll when parameter 2 has
bit `$10` set. Reset discards partial commands. Nonzero pretrack and other commands
remain explicit unsupported accesses; implied seek and FIFO thresholds have no
transfers to affect without a drive. `a1e1e0f` adds four regression tests.

This is not hardware validation; clearing partial
commands on reset is an explicit local behavior.

The boot probe now reaches D2=`$03` (SPECIFY) at the same FIFO address `$02014105`
and PC `$04081E44`. `247f332` checks the instruction and D2 so the old CONFIGURE
failure cannot falsely pass. Full run: **111,685,817 instructions**, counts vary.
**NeXTSTEP boot is not verified.** Build/diff check passed, **114 external-enabled
tests passed** in 172.326 seconds, and **50 CLI checks passed**.

No M68K instructions changed this cycle; direct sibling status remained clean at
`369b45f`. This was a reproduced device-command blocker, not a demonstrated generic
CPU defect; CPU completeness is not established. Next investigate SPECIFY.
Metal/custom guest modes were unchanged; further floppy commands, DMA/media,
GUI attachment, writable storage, input and custom guest resolutions remain work.
No parity folders were supplied, so no parity mirroring was performed.

### Cycle 39 — Disconnected floppy SPECIFY

`7abd1df` accepts SPECIFY ($03) and exactly two parameter bytes without a result
phase or interrupt side effects. Transfer timing and DMA-mode effects remain
unmodeled without a drive. Reset clears partial commands. `53912e7` updates the
CONFIGURE unsupported-command check; `1c70f0b` adds four SPECIFY regressions for
framing, command-valued parameters, reset cancellation and interrupt preservation.

This is not hardware validation. Reset cancellation retains the existing local subset policy.

`5e3e48f` tracks the new boundary: **PERPENDICULAR MODE ($12)**, write `$02014105`
at PC `$04081E44`, opcode `$1142`, D2 low byte `$12`. Full run: **111,178,616
instructions** (counts vary). **NeXTSTEP boot is not verified.** Build and diff
check passed; **118 external-enabled tests passed** in 172.717 seconds and
**50 CLI checks passed**.

No M68K instructions changed: the observed blocker was a device command, not a
demonstrated generic CPU defect. Sibling status was clean at `369b45f`; CPU
completeness is not established. Next investigate PERPENDICULAR MODE. Metal and
custom guest modes were not changed. Remaining commands/media, writable storage,
input and custom guest resolutions remain unfinished. No parity folders supplied.
### Cycle 40 — Disconnected floppy PERPENDICULAR MODE

`7a6809f` accepts command $12 and exactly one parameter without a result phase
or interrupt changes. Recording-mode effects remain unmodeled without a drive.
Reset discards a partial command. `4b04d63` adds four regressions covering framing,
command-valued parameters, reset paths, interrupt preservation and absent boards.

The handler takes its parameter and sets ready. This is not hardware validation;
reset cancellation is local policy.

`82552f1` replaces the old expected-failure diagnostic with completed FIFO-write
tracking and a 150-million-instruction execution milestone. The supplied assets
accepted bytes `13 00 58 00 03 A4 1E 12 03` and exhausted the budget without an
unsupported-access error. The full run ended at PC `$0409F5AA`, with recent PCs
in `$0409F592–$0409F5D8`. This does not establish forward boot progress beyond
initialization or explain that loop. **NeXTSTEP boot is NOT verified.**

Build and diff check passed; **122 external-enabled tests passed** in 216.249
seconds; **50 CLI checks passed**. Next investigate execution around `$0409F592`
and determine whether it is waiting for a device or exposes a generic CPU issue.
No M68K instructions were added or changed this cycle; sibling status was clean
at `369b45f`. CPU correctness/completeness is not established by this milestone.
Metal/custom guest modes were unchanged; the requested complete emulator and
custom guest resolutions remain unfinished. No parity folders were supplied.



### Cycle 41 — Distinguish repeated delays from a stalled timer

`d127c7d` instruments the supplied guest's loop at `$0409F592` and its exit at
`$0409F5DA` in `Tests/MacXTTests/DiskBootTests.swift`. The diagnostic now checks
that delays return repeatedly after 140 million instructions, samples the elapsed
value and comparison threshold, verifies the event-counter byte addresses, and
prints a bounded frame-chain sample. These are asset-specific test hooks, not
machine behavior or general guest symbol identification.

The full 150-million-instruction run observed **1,214,257 loop iterations and
8,608 exits**, including **1,584 exits after 140 million instructions**. Three
late exits had D0=1003 and A0=1001; A1–A4 addressed `$0211A003` through `$0211A000`.
The sampled return addresses were `$040146BA`, `$04014564`, `$0401381E`,
`$04013496`, `$0401A718`. Counts vary between runs. Thus this is not one permanently
stuck invocation of the observed delay loop. The outer caller's reason for
repeated delays remains unknown; investigate `$040146BA` next. This does not
establish successful boot or rule out CPU/device defects elsewhere.

Build/diff check passed; **122 external-enabled tests passed** in 221.927 seconds
and **50 CLI checks passed**. **NeXTSTEP boot is NOT verified.** No production
CPU or device behavior changed. No missing CPU instruction was demonstrated, so
none was added to M68K; sibling status was clean at `369b45f`. Metal and custom
guest resolutions were unchanged. No parity folders were supplied. Evidence for
this cycle is local instruction/register traces and executed tests, not a claimed
external reference retrieval.

The implementation is intentionally incomplete: device
space, bus-error exception delivery and model-dependent maps remain future work.
