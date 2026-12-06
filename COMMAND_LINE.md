# MacXT on the command line

MacXT is one executable. Double-clicked as **MacXT.app** it opens a window in which you
choose the machine and disk images from the toolbar; it opens the way you left it.
Started from a terminal with options,
the same executable opens that window with the machine already set up and running, or
runs a ROM without any window.

No ROM, operating system or disk image comes with MacXT. Supply images you have the
right to use.

## Getting MacXT

There are three ways. Each gives the same executable, with the options below.

### Download the signed app

The release on GitHub is **MacXT.app** in a zip file: Universal (Apple silicon and
Intel), signed with a Developer ID and notarized by Apple, for macOS 14 or later.

1. Download `MacXT-<version>-universal.zip` from
   [Releases](https://github.com/AgentiLoop/MacXT/releases/latest), and `SHA256SUMS.txt`
   beside it if you want to check the file. With GitHub's `gh` tool:

   ```sh
   gh release download --repo AgentiLoop/MacXT --pattern '*.zip' --pattern SHA256SUMS.txt
   shasum -a 256 -c SHA256SUMS.txt       # MacXT-<version>-universal.zip: OK
   ```

2. Open the zip file and move **MacXT.app** to Applications.
3. Double-click it, or use the executable inside it on the command line:

   ```sh
   /Applications/MacXT.app/Contents/MacOS/MacXT --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img
   ```

`spctl --assess --verbose=2 --type execute /Applications/MacXT.app` answers "accepted"
and "source=Notarized Developer ID" for it.

### Compile on the command line

Requirements: macOS 14 or later, a Swift 6 toolchain, and Metal.

```sh
git clone https://github.com/AgentiLoop/MacXT.git
cd MacXT
swift build -c release                # makes .build/release/MacXT
swift test                            # optional: the tests
.build/release/MacXT --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img
```

Use a release build: a debug build is many times slower.

Swift Package Manager fetches the two CPU cores,
[M68K](https://github.com/AgentiLoop/M68K) and [I860](https://github.com/AgentiLoop/I860),
at the versions that `Package.resolved` records. `swift package update` moves them to
the newest release of each.

### Build the app

In the same folder:

```sh
Bundle/make-app.sh                # makes .build/MacXT.app
open .build/MacXT.app             # or move it to Applications first
```

`make-app.sh` compiles for Apple silicon and Intel, draws the icon, and puts the
executable, the MacXT Tools floppy disk and the licenses in the bundle. It signs with
the first Developer ID Application identity in the keychain (`SIGN_ID` names another)
and falls back to an ad-hoc signature without one.

```sh
Bundle/make-app.sh --release      # also notarized, stapled and zipped
```

`--release` is how the download is made. It needs that identity and a notarytool
keychain profile, `App Store Connect Profile` unless `NOTARY_PROFILE` names another,
and leaves `.build/MacXT-<version>-universal.zip` and `.build/SHA256SUMS.txt`.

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
| `--network-speed N` | The speed of the Ethernet link in megabits a second: `10` (the real boards', and the default), `100`, `1000` or `2500`. See "The network" below. |
| `--super-charger N` | `2` or `4`: Machine > Super Charger, on any machine. `--super-turbo` remains a compatibility alias. See "Super Charger" below. |
| `--no-atc-fix` | Turn off Machine > ATC Sound Fix, so that ATC sounds with a zero frame count (DarkForest's) play silence, as NeXT's DSP decoder does with them. See "The ATC Sound Fix" below. |
| `--color` | NeXTstation Color instead of the NeXTcube. |
| `--turbo` | NeXTcube Turbo; with `--color`, NeXTstation Turbo Color. Needs a turbo ROM. |
| `--screen 1920x1080` | A 1920 by 1080 guest screen instead of 1120 by 832, on any of the four machines. With `--dimension` it is the NeXTdimension board's screen that has that size, and the MegaPixel Display keeps 1120 by 832. |
| `--dimension PATH` | NeXTdimension board (32-bit color) with this 128 KiB EEPROM image. NeXTcube only. |

`--super-charger` is newer than the 0.0.4 download, and so are System Info, the web
browser's Color menu, the toolbar's shutdown notice and the text in the ROM panel. They
are in the source: compile MacXT as above to have them now.

`open` starts the app with options as well:

```sh
open -n /Applications/MacXT.app --args --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img
```

In the window, click the guest screen to give it the keyboard and capture the mouse;
**Escape releases the mouse**. Command keys go to the guest, except Command-Q. Option is
the NeXT Alternate key.

The toolbar's first menu, which is also the top of the **Machine** menu, chooses the
machine:

- **NeXTcube**, **NeXTcube with NeXTdimension**, **NeXTstation Color**, **NeXTcube Turbo**
  and **NeXTstation Turbo Color** are ready made: each sets the processor, the board and
  the ROM. A machine whose ROM file was never chosen asks for it, in a panel that says
  which one it wants: the ROM of the NeXTcube and the NeXTstation Color (Rev 2.5 v66),
  the ROM of the turbo machines (Rev 3.x) or the NeXTdimension board's EEPROM image.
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

The rest of the menus, each item with its option and with what it acts on:

| Menu item | Option | Acts on |
| --- | --- | --- |
| **Machine > Real Speed** | none | The running machine. It holds the guest to the speed of a 25 MHz machine; otherwise the guest runs as fast as it can while it has work to do. |
| **Machine > Super Charger**: Off, 2×, 4× | `--super-charger 2` or `4` | The next Start, not Reset. See "Super Charger" below. |
| **Machine > Screen Size**: 1120 × 832, 1920 × 1080 | `--screen 1920x1080` | The next Start. Another size than 1120 by 832 needs a 68040, and is off without one. |
| **Machine > Show Display**: Automatic, MegaPixel Display, NeXTdimension | none | The running machine: which screen the window shows. Off without a NeXTdimension board. |
| **Machine > CD-ROM Drive** | `--no-cd-drive` | The next Start. |
| **Machine > Network** | `--no-network` | The next Start. |
| **Machine > Network Speed**: 10 Mb, 100 Mb, 1 Gb, 2.5 Gb | `--network-speed` | The next Start. Off while Network is off. |
| **Machine > Sound** | `--no-sound` | The running machine. |
| **Machine > ATC Sound Fix** | `--no-atc-fix` | The next Start. |
| **Window > 50% Size** to **200% Size** | none | The window: its size in percent of the guest screen (50, 75, 100, 125, 150, 200). A size the Mac's display has no room for is off. |
| **Debug > Log Status** | none | Writes the machine's state, and the reason if it halts, to `~/Library/Logs/MacXT/`. |

The **Disk** menu begins with **New Blank Hard Disk Image…**, which makes an empty hard
disk image of 16 to 2048 MiB, and **Create Bootable OPENSTEP CD Copy…**, which makes a
copy of the OPENSTEP 4.2 User CD image that boots on the 68k machines. The
[user guide](USERGUIDE.md) has the steps for both.

The **Disk** menu, and the CD-ROM and Floppy menus in the toolbar, change what is in the
two drives while the machine runs:

- **Insert CD-ROM Image…** puts an image file in the CD-ROM drive, **Use CD-ROM Drive**
  the disc that is in one of the Mac's own CD, DVD or Blu-ray drives, and **Eject
  CD-ROM** takes it out. NeXTSTEP shows an inserted disc on its own after a few seconds.
- **Insert Floppy Disk Image…** puts an image in the floppy drive that the guest can
  write to, **Insert Floppy Disk Image Write-Protected…** one it cannot. **New Blank
  Floppy Disk** makes an empty image of 720 KB, 1.44 MB or 2.88 MB, which NeXTSTEP then
  offers to initialize. **Eject Floppy Disk** takes the disk out.
- **Insert MacXT Tools Disk** puts MacXT's own floppy disk in the drive, write-protected.
  See "The MacXT Tools disk" below.

Ejecting a disk in NeXTSTEP (Disk > Eject in the Workspace) empties the drive here too.
A machine started without the CD-ROM drive gets a disc chosen later at its next Start.

The right end of the toolbar says **Please wait for system shutdown...** while the
guest's system shuts down (a 68040 machine: from when init is stopped or the kernel is
asked to halt or restart, until the power is off or the ROM runs again), and why a
machine is not running: **Safe to quit MacXT**
once the guest has shut down and powered itself off, otherwise why it halted or could
not start. Pause and Reset are available once a machine has been started.

### The ATC Sound Fix

The ATC Sound Fix is by Todd Bruss. It is MacXT's own work.

Some sounds that NeXT shipped, the three of the DarkForest demo among them, are
compressed in NeXT's ATC format with a zero where each frame's byte count belongs.
NeXT's DSP decoder takes a zero count for the end of the sound and plays nothing. With
the fix on, MacXT gives such a frame a count as the sound is carried to the DSP, and the
sound plays. The disk image and the machine's memory are not changed, and a sound whose
counts are there passes through as it is.

- **Menu:** **Machine > ATC Sound Fix**, on unless you turn it off. It applies to the
  next machine started and is remembered with the machine.
- **Command line:** on as well. `--no-atc-fix` turns it off:

  ```sh
  $MacXT --rom Rev_3.3_v74.BIN --hd hd.img --turbo --color --no-atc-fix
  ```

It was checked in the test harness, which records the machine's sound output, and not
yet by ear. It handles mono sounds in the format DarkForest uses.
[DSP_EMULATION.md](DSP_EMULATION.md) has what was measured and the limits.

### Super Charger

**Machine > Super Charger** (`--super-charger 2` or `4`) makes the next machine started do
two (2×) or four (4×) times the processor and memory work in the same time of its
devices. It is not one of the turbo boards, which are other machines with their own ROM:
it works on every machine and with every processor, and it is remembered and saved with
the machine like the rest of the Machine menu.

Only the processor and its memory are faster. The devices keep their time: the timers,
the clock chip, the screen's retrace, the sound and the disks run as they do without it,
so the guest's clock stays right. MacXT does not model the bus cycle by cycle, with or
without Super Charger: every instruction counts as the same share of the devices' time,
and Super Charger makes that share a half or a quarter. With **Real Speed** on, the Mac
runs two or four times the instructions a second; with it off the machine already runs
as fast as the Mac lets it, and what changes is how much it gets done between two ticks
of its own clock.

Measured without a window, NeXTSTEP 3.3 from an installed hard disk, looking at the
screen every 20 seconds of the machine's time (the disk image used checks its file
system and starts again once on the way, also without Super Charger): a NeXTcube (Rev 2.5
v66) shows the Workspace at 120 seconds, with 2× at 80 and with 4× at 60; a NeXTstation
Turbo Color (Rev 3.3 v74) at 140, with 2× at 100 and with 4× at 80. The clock chip
counted the same seconds as the devices in every run. Starting up is not twice as fast
because much of it is waiting for devices. Not tried yet with Super Charger: OPENSTEP 4.2,
a NeXTdimension board, the 68030, sound by ear and the window itself.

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

#### The link's speed

The Ethernet of the real boards is 10 Mb. **Machine > Network Speed** (`--network-speed`)
makes the link 100 Mb, 1 Gb or 2.5 Gb for the next machine started, on all the machines.
Nothing changes in the guest: the boards' Ethernet controller has no setting for a speed,
and NeXTSTEP's own driver is used as it is. What changes is how closely frames follow
one another. At 10 Mb the controller moves a frame every 500 microseconds; at the higher
speeds it moves one 50, 5 or 2 microseconds after the last, and takes a frame from the
network as soon as NeXTSTEP's driver is ready for it.

How much faster that is was measured with NeXTSTEP 3.3 on a NeXTstation Turbo Color (an
Apple M4 Mac, Real Speed off): 8 MiB over one TCP connection between a program in the
machine and one on the Mac, in megabits a second by the machine's own clock and, in
parentheses, by the Mac's.

| Link | To the machine | From the machine | To it, 32 KiB socket buffers | From it, 32 KiB socket buffers |
| --- | --- | --- | --- | --- |
| 10 Mb | 8.2 (39) | 6.8 (27) | 11.4 (52) | 7.1 (29) |
| 100 Mb | 11.3 (50) | 7.1 (28) | 13.8 (68) | 7.1 (29) |
| 1 Gb | 11.5 (52) | 7.1 (28) | 14.0 (70) | 7.3 (30) |
| 2.5 Gb | 11.5 (53) | 7.1 (29) | 14.0 (70) | 7.3 (30) |

At 10 Mb the link is what holds a transfer to the machine back; from 100 Mb on it is the
machine's 25 MHz processor, which is busy all the time with NeXTSTEP's TCP/IP, so 1 Gb
and 2.5 Gb bring next to nothing over 100 Mb. By its own clock a NeXTcube
measured the same within a few percent at 10, 100 and 2500.

### The MacXT Tools disk

**Disk > Insert MacXT Tools Disk** puts a floppy disk in the drive that comes inside
MacXT. It is write-protected: it is the application's own copy.

| On the disk | What it is |
| --- | --- |
| `WebBrowser.app` | A web browser for NeXTSTEP whose pages WebKit renders on the Mac. |
| `SystemInfo.app` | Shows what the running machine has. |
| `ReadMe.txt` | What the two are and how to use them. |
| `LICENSE.txt` | The MIT License of the two applications. |
| `Source` | What the two are built from, with NeXT's Developer tools. |

Start them from the disk or copy them to your Apps folder first. Both talk to MacXT over
the machine's network, so **Machine > Network** must be on. A machine started with its
network on finds three services of MacXT at the gateway, `mac` (10.0.2.2): port 3333 for
the web browser, 3334 for System Info's report and 3335 for System Info's Copy.

#### The web browser

The pages **WebBrowser.app** shows are rendered by WebKit on the Mac, out of sight, so
today's web works in it.

- Type an address, or words to search for, in the field and press Return. Back,
  Forward and Reload (Stop while a page loads) are buttons and menu commands.
- Click, drag and type in the page as in any window. The arrow keys scroll, or move the
  cursor in a text field; Up and Down scroll by nearly a page.
- A file that a page downloads is saved in `Downloads` in your home folder in NeXTSTEP.
  When a page asks for a file to upload, an Open panel in NeXTSTEP lets you choose it.
- Resizing the window resizes the page. A pop-up menu of a page opens in the page.
- **Text Smoothing** in its menu keeps 100%, 75%, 50% or 25% of the Mac's smoothing of
  text, or none of it (**Off**).
- **Color** in its menu, on a color machine, sets how many colors the Mac sends. See
  below.

Only what changes on the page is sent to the machine, up to 60 times a second: typing
and small changes are immediate, a whole new page takes a fraction of a second.

A monochrome machine shows the page in four grays. A color machine starts with 4,096
colors, and the **Color** menu changes that:

| Color menu | What the Mac sends | Where |
| --- | --- | --- |
| **256 Colors** | One byte a pixel, dithered. | Every color machine. |
| **4096 Colors** | Two bytes a pixel, dithered. What the browser starts with. | Every color machine. |
| **Thousands** | Two bytes a pixel (65,536 colors), dithered. | A NeXTdimension screen. |
| **Millions** | Four bytes a pixel, the page as the Mac draws it. | A NeXTdimension screen. |

The Mac answers a choice by sending the whole page again in that format, and the status
line at the bottom of the window then names it. Fewer colors are less to send; more
colors are closer to the page as the Mac draws it. Thousands and Millions are in the
menu only on a screen with eight bits for each color.

`MacXT --web-host` runs only the Mac's side of the browser, on port 3333 of the Mac's
loopback address, for a WebBrowser whose machine has no such service in its own network.

#### System Info

**SystemInfo.app** shows what the machine that is running was built with. MacXT writes
the report and the application shows it line by line:

- the processor, the board and the **Super Charger** setting, with the processor's
  timing as a MHz equivalent. MacXT counts four clocks to an instruction; it is not a
  measured frequency.
- the memory installed, and the FPU.
- the CPU board's video memory, its screen size and its colors: four grays, or 4,096
  colors.
- the network link's speed, as it is configured and not as measured.
- with a NeXTdimension board, its i860, its video memory, its screen size and its
  colors.

**Refresh** (Command-R) reads the report again. It is of the running machine, not of
what is chosen for the next Start. **Copy** (Command-C) puts the report on NeXTSTEP's
pasteboard and asks MacXT to put the same report on the Mac's clipboard. MacXT copies
its own text: nothing the guest sends reaches the Mac's clipboard, and neither service
runs a command or writes a file. System Info needs no Internet connection.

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

# And with a 1 Gb Ethernet link and Super Charger at 4×
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin --screen 1920x1080 \
       --network-speed 1000 --super-charger 4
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
