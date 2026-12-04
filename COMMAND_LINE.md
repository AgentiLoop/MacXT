# MacXT on the command line

MacXT is one executable. Double-clicked as **MacXT.app** it opens a window in which you
choose the machine and disk images from the toolbar; it opens the way you left it.
Started from a terminal with options,
the same executable opens that window with the machine already set up and running, or
runs a ROM without any window.

There are two ways to get it on the command line:

```sh
# From the app bundle (downloaded, or built with Bundle/make-app.sh)
/Applications/MacXT.app/Contents/MacOS/MacXT --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img

# Built from source, no bundle
swift build -c release
.build/release/MacXT --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img
```

Use a release build: a debug build is many times slower.

No ROM, operating system or disk image comes with MacXT. Supply images you have the
right to use.

## Window options

With `--rom`, the machine starts at once. Without it, the window waits for you to press
Start, which asks for the ROM; the other options still fill in the toolbar.

A window opened with any of these options has what they say and nothing else: it does
not take up the setup that MacXT remembers, and what you change in it is not remembered
either. The ROM files and the saved machines are still in its menu.

| Option | Meaning |
| --- | --- |
| `--rom PATH` | NeXT ROM image, 64 or 128 KiB. Rev 2.5 v66 for the non-turbo machines, a Rev 3.x ROM (v74 was tested) for the turbo machines. |
| `--hd PATH` | Hard disk image at SCSI ID 0, 512-byte blocks. **It is written in place**, so use a working copy. |
| `--cd PATH` | The disc in the CD-ROM drive, which is at the next SCSI ID: an image such as the NeXTSTEP 3.3 installation CD's `.iso` file, or the device of a disc in one of the Mac's drives (`/dev/rdisk7`). Read only. |
| `--no-cd-drive` | Leave the CD-ROM drive out when no disc is given. NeXTSTEP waits about 15 seconds for an empty drive while it starts up. |
| `--floppy PATH` | The disk in the floppy drive: an image of 737,280, 1,474,560 or 2,949,120 bytes. **It is written in place** unless the file is read-only or `--floppy-locked` is given. |
| `--floppy-locked` | Write-protect the floppy disk. |
| `--no-sound` | Do not play the guest's sound. |
| `--no-network` | Leave the Ethernet connector empty. |
| `--no-atc-fix` | Turn off Machine > ATC Sound Fix, so that ATC sounds with a zero frame count (DarkForest's) play silence, as NeXT's DSP decoder does with them. See [DSP_EMULATION.md](DSP_EMULATION.md). |
| `--color` | NeXTstation Color instead of the NeXTcube. |
| `--turbo` | NeXTcube Turbo; with `--color`, NeXTstation Turbo Color. Needs a turbo ROM. |
| `--screen 1920x1080` | A 1920 by 1080 guest screen instead of 1120 by 832, on any of the four machines. With `--dimension` it is the NeXTdimension board's screen that has that size, and the MegaPixel Display keeps 1120 by 832. |
| `--dimension PATH` | NeXTdimension board (32-bit color) with this 128 KiB EEPROM image. NeXTcube only. |

In the window, click the guest screen to give it the keyboard and capture the mouse;
**Escape releases the mouse**. Command keys go to the guest, except Command-Q. Option is
the NeXT Alternate key.

The toolbar's first menu, which is also the top of the **Machine** menu, chooses the
machine:

- **NeXTcube**, **NeXTcube with NeXTdimension**, **NeXTstation Color**, **NeXTcube Turbo**
  and **NeXTstation Turbo Color** are ready made: each sets the processor, the board and
  the ROM. A machine whose ROM file was never chosen asks for it.
- **My Machines** lists the machines you saved. **Save Current as…** saves the machine
  with its ROM, its disks, the screen size and the Machine menu's settings under a name;
  **Manage Machines…** renames and deletes them.
- **ROM Files** shows the three files and changes them: the ROM of the NeXTcube and the
  NeXTstation Color, the ROM of the turbo machines, and the NeXTdimension board's EEPROM.
- **Custom** sets the processor, the board and the NeXTdimension board one by one.

MacXT remembers the machine, the disks and the Machine menu's settings in its user
defaults (`com.agentiloop.MacXT`: `LastMachine`, `ROMs` and `Machines`). The next time it
opens it has them again and waits for Start: the hard disk image is written in place, so
nothing starts by itself. A file that is no longer there is marked "(missing)" in the
toolbar, and Start says which one it is.

Menus: **Machine > Real Speed** holds the guest to the speed of a 25 MHz machine
(otherwise it runs as fast as it can while it has work to do); **Machine > Screen
Size** is the menu form of `--screen` (another size than 1120 by 832 needs a 68040, and is off without one), and **Machine > Show Display** chooses which
screen the window shows, the MegaPixel Display or the NeXTdimension; **Machine > CD-ROM Drive** and
**Machine > Sound** are the menu forms of `--no-cd-drive` and `--no-sound`, and **Machine
> Network** that of `--no-network`, and **Machine > ATC Sound Fix** that of `--no-atc-fix`, for the next machine started; **Debug >
Log Status** writes the machine's state, and the reason if it halts, to
`~/Library/Logs/MacXT/`.

The **Disk** menu, and the CD-ROM and Floppy menus in the toolbar, change what is in the
two drives while the machine runs:

- **Insert CD-ROM Image…** puts an image file in the CD-ROM drive, **Use CD-ROM Drive**
  the disc that is in one of the Mac's own CD, DVD or Blu-ray drives, and **Eject
  CD-ROM** takes it out. NeXTSTEP shows an inserted disc on its own after a few seconds.
- **Insert Floppy Disk Image…** puts an image in the floppy drive that the guest can
  write to, **Insert Floppy Disk Image Write-Protected…** one it cannot. **New Blank
  Floppy Disk** makes an empty image of 720 KB, 1.44 MB or 2.88 MB, which NeXTSTEP then
  offers to initialize. **Eject Floppy Disk** takes the disk out.

Ejecting a disk in NeXTSTEP (Disk > Eject in the Workspace) empties the drive here too.
A machine started without the CD-ROM drive gets a disc chosen later at its next Start.

The right end of the toolbar says why a machine is not running: **Safe to quit MacXT**
once the guest has shut down and powered itself off, otherwise why it halted or could
not start. Pause and Reset are available once a machine has been started.

### The network

The machine's Ethernet is on a private network whose gateway is the Mac, and through it
the machine reaches whatever the Mac reaches. It needs no setting up on either side and
no privileges: NeXTSTEP 3.3 with its factory settings configures itself when it starts.

| Address | What it is |
| --- | --- |
| `10.0.2.15` | The machine, named `next`. |
| `10.0.2.2` | The gateway, named `mac`. A connection to it reaches the Mac itself (its loopback address), so `telnet mac 8080` talks to a server running on the Mac. |
| `10.0.2.3` | The name server, which passes queries on to the Mac's. |

TCP connections, UDP and `ping` work from the machine outward. Nothing outside can
connect to the machine, and other machines on the Mac's own network do not see it.

### The web browser

**Disk > Insert MacXT Tools Disk** puts a floppy disk in the drive that holds
**WebBrowser.app** for NeXTSTEP 3.3 (and its source). Start it from the disk or copy it
to your Apps folder first. The pages it shows are rendered by WebKit on the Mac, out of
sight, so today's web works in it; the network must be on.

- Type an address, or words to search for, in the field and press Return. Back,
  Forward and Reload (Stop while a page loads) are buttons and menu commands.
- Click, drag and type in the page as in any window. The arrow keys scroll, or move the
  cursor in a text field; Up and Down scroll by nearly a page.
- A file that a page downloads is saved in `Downloads` in your home folder in NeXTSTEP.
  When a page asks for a file to upload, an Open panel in NeXTSTEP lets you choose it.
- Resizing the window resizes the page.

Only what changes on the page is sent to the machine, up to 60 times a second: typing
and small changes are immediate, a whole new page takes a fraction of a second. A color
machine shows 4,096 colors, a monochrome one four grays, both dithered.

`MacXT --web-host` runs only the Mac's side of the browser, on port 3333 of the Mac's
loopback address, for a WebBrowser whose machine has no such service in its own network.

### Examples

```sh
MacXT=/Applications/MacXT.app/Contents/MacOS/MacXT

# NeXTcube from an installed hard disk
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img

# NeXTstation Turbo Color with a 1920 by 1080 screen
$MacXT --rom Rev_3.3_v74.BIN --hd hd.img --turbo --color --screen 1920x1080

# NeXTstation Color (non-turbo) with a 1920 by 1080 screen
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --color --screen 1920x1080

# NeXTcube with a NeXTdimension board
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin

# The same with a 1920 by 1080 screen on the board, in 32-bit color
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin --screen 1920x1080
```

### Installing NeXTSTEP 3.3 on a new hard disk

The Rev 2.5 ROM of the non-turbo machines does not start up from a CD-ROM drive, so
they are started from the boot floppy disk that came with the CD (a 1.44 MB image; it is
only read here). With these drives the sequence was run, on the NeXTcube, up to the
graphical installer's package list; copying the packages was last done by hand before
the drives existed, with the CD image attached as a plain disk. None of it is covered
by an automated test.

```sh
mkfile -n 1g hd.img        # a new, empty 1 GiB hard disk image
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --cd NeXTSTEP_3.3_user.iso \
       --floppy 3.3_Boot_Disk.img --floppy-locked
```

1. The ROM finds no system on the empty disk and stops at its `NeXT>` prompt. Type
   `bfd` and Return to start from the floppy disk; the system it loads continues from
   the CD-ROM. (A turbo machine with a Rev 3.3 ROM needs no floppy disk: typing
   `bsd(1,0,0)sdmach rootdev=sd1` started the installer from the CD-ROM itself.)
2. Answer the installer's questions in the console (1 for English, 1 to install on the
   hard disk, 1 to begin) and press Return when it asks to restart.
3. The machine starts from the hard disk into the graphical installer. Choose the
   packages, click Install, and click Restart when it has finished.

## Running a ROM without a window

`--probe-rom` executes a ROM for a number of instructions and prints where it stopped.
It is a diagnostic for emulator development.

| Option | Meaning |
| --- | --- |
| `--probe-rom PATH` | ROM image to run. |
| `--cpu 68000\|68020\|68030\|68040` | Processor; 68040 if omitted. The 68000 and 68020 are experimental. |
| `--probe-limit N` | Instructions to run, 1 to 100,000,000; 100,000 if omitted. |
| `--color`, `--turbo` | As above. |
| `--scsi-disk PATH` | Read-only image with 512-byte blocks at SCSI ID 0. |
| `--scsi-cdrom PATH` | Read-only image with 2048-byte blocks at SCSI ID 0. Only one of the two. |

The report has the final program counter, the last 16 instruction addresses, D0–D7,
A0–A7 and SR. Exit status: 0 when the CPU executed STOP, 1 for an option or file error,
2 when execution failed, 3 when the instruction limit was reached.

## Building

```sh
swift build -c release            # the executable alone: .build/release/MacXT
Bundle/make-app.sh                # .build/MacXT.app, Universal, signed
Bundle/make-app.sh --release      # also notarized, stapled and zipped
```

`make-app.sh` signs with the first Developer ID Application identity in the keychain
(`SIGN_ID` overrides it) and falls back to an ad-hoc signature without one. `--release`
needs that identity and a notarytool keychain profile, `App Store Connect Profile`
unless `NOTARY_PROFILE` names another.

Requirements: macOS 14 or later, a Swift 6 toolchain, and Metal. Swift Package Manager
fetches the two CPU cores, [M68K](https://github.com/AgentiLoop/M68K) and
[I860](https://github.com/AgentiLoop/I860).
