# MacXT on the command line

MacXT by Todd Bruss. The [M68K](https://github.com/AgentiLoop/M68K),
[I860](https://github.com/AgentiLoop/I860) and [DSP56003](https://github.com/AgentiLoop/DSP56003)
Swift packages are by Todd Bruss.

MacXT is one executable. Double-clicked as **MacXT.app** it opens a window in which you
choose the machine and disk images from the toolbar; it opens the way you left it.
Started from a terminal with options,
the same executable opens that window with the machine already set up and running, or
runs a machine or a ROM without any window.

The MacXT Tools floppy disk image is included. NeXT ROMs and operating system images
are not. Supply system media you have the right to use.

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

Swift Package Manager fetches the three processors,
[M68K](https://github.com/AgentiLoop/M68K), [I860](https://github.com/AgentiLoop/I860)
and [DSP56003](https://github.com/AgentiLoop/DSP56003), at the versions that
`Package.resolved` records. `swift package update` resolves newer
versions within the version requirements in `Package.swift`, not arbitrary major releases.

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
| `--startup hd`, `ssd`, `cd` (or `iso`), `floppy` (or `fd`) | The startup disk: the toolbar's Startup menu. `hd` (the default) the `--hd` image; `ssd` the `--pv-disk` SSD (`--ssd-bootstrap` of earlier versions is ignored); `cd` the `--cd` image, with the CD-ROM drive moved to SCSI ID 0 and the hard disk after it; `floppy` the `--floppy` disk, by setting the ROM's boot command in NVRAM to `fd`. Measured: a turbo machine with the Rev 3.3 v74 ROM and `--startup iso --cd openstep42-m68k-boot.iso` starts the OPENSTEP installer with nothing typed; the Rev 2.5 v66 ROM with `--startup floppy` and the NeXTSTEP 3.3 boot floppy disk loads from the floppy and waits for the CD-ROM, as `bfd` does. The Rev 2.5 v66 ROM does not start from a CD-ROM. Applies on the next Start. |
| `--pv-disk FILE` | The SSD: MacXT's own disk without SCSI in between. With `--startup ssd` the machine starts from it; otherwise it is a second disk, for which the guest needs MacXT's driver. `--pv-read-only` protects it. |
| `--no-sound` | Do not play the guest's sound. |
| `--no-microphone` | A NeXT program that records gets silence instead of what the Mac's microphone hears. |
| `--no-clipboard` | What is copied stays where it is: on the Mac or in the NeXT. Otherwise SharedClipboard.app, turned on in the NeXT, makes one of both. Needs the private network. |
| `--share FOLDER`, `--share-read-only` | A folder of this Mac that NeXTSTEP finds by itself as `/Net/mac/Shared`, with nothing to set up there. Whoever uses the NeXT may change and delete what is in it, unless it is read-only. Needs the private network. |
| `--printer QUEUE`, `--print-folder FOLDER` | Where NeXTSTEP's printer "Mac" prints to: a print queue of this Mac (`lpstat -e` lists them) or files in a folder. Without a window only the folder can be used; it brings the network with it. |
| `--no-network` | Leave the Ethernet connector empty. |
| `--optical FILE` | A 256 MB optical disk in the NeXTcube's drive (not the Turbo's; it has none). `--optical-locked` write-protects it, `--optical-drive` builds the drive in without a disk. |
| `--network-speed N` | The speed of the Ethernet link in megabits a second: `10` (the real boards', and the default), `100`, `1000` or `2500`. See "The network" below. |
| `--boot-command TEXT` | The ROM's boot command, kernel arguments included, written into NVRAM at Start: MacXT's boot-args. `sd -s` boots NeXTSTEP single-user (checked with NeXTSTEP 3.3 and the Rev 2.5 v66 ROM: it reaches the single-user shell); `fd` boots the floppy disk. At most 11 characters, the room the NVRAM has (the ROM's own `p` command refuses longer ones). It takes the place of the `--startup` boot drive. Boot > Boot Command…; also windowless. |
| `--nvram PATH` | Keep the NVRAM (the clock chip's 32 bytes: boot command, verbose switch and the rest the ROM's `p` command sets) in this file: read at Start, written when the machine is switched off, powers down or MacXT quits. Machine > NVRAM File. Without it every Start begins from MacXT's defaults. |
| `--bridge IF` | Bridge the Ethernet onto this Mac interface (`en0`) through `/dev/bpf*` instead of the private network: the guest is on the LAN with its ROM's Ethernet address. Needs read and write access to `/dev/bpf*`; use a wired interface. The gateway services are not there while bridged. Machine > Network Connection. |
| `--forward-port MAC:NEXT` | A port of this Mac that leads to one of the NeXT, on the private network; several in one list: `--forward-port 8023:23,8021:21`. See "The network" below. |
| `--i860 xp` | Optional: XP (N11) is always used. Machine > i860 displays the CPU-matched rate: 25/33 MHz for 68040, 50/66 MHz for 68060 (standard/Turbo). No model selector. |
| `--jit` | Run the 68040's common integer instructions as compiled AArch64 code (arm64 Macs only; see "Running a machine without a window" and JIT.md). The machine behaves the same: the same picture and registers as interpreting, on every boot checked. NeXTSTEP 3.3 and OPENSTEP 4.2 started about 1.7 times as fast (see "The JIT" below). The window's **Boot > Compiled 68040 Code (JIT)** is the same switch: kept with the machine, applies on the next Start. A window opened with options has only what they say, so it needs `--jit` itself. |
| `--no-atc-fix` | Turn off Machine > ATC Sound Fix, so that ATC sounds with a zero frame count (DarkForest's) play silence, as NeXT's DSP decoder does with them. See "The ATC Sound Fix" below. |
| `--color` | NeXTstation Color instead of the NeXTcube. |
| `--turbo` | NeXTcube Turbo; with `--color`, NeXTstation Turbo Color. Needs a turbo ROM. |
| `--screen 1920x1080`, `1920x1088`, `1680x1280` or `2048x1280` | A larger guest screen (1920 by 1080, 1920 by 1088, 1680 by 1280 or 2048 by 1280) instead of 1120 by 832, on any of the four machines. With `--dimension` it is the NeXTdimension board's screen that has that size, and the MegaPixel Display keeps 1120 by 832. |
| `--dimension PATH` | NeXTdimension board (24-bit RGB color in a 32-bit framebuffer) with this 128 KiB EEPROM image. A 68040 NeXTcube or NeXTcube Turbo only. |

`open` starts the app with options as well:

```sh
open -n /Applications/MacXT.app --args --rom ~/NeXT/Rev_2.5_v66.BIN --hd ~/NeXT/hd.img
```

In the window, click the guest screen to give it the keyboard and capture the mouse;
**Escape releases the mouse**. While the mouse is captured every key goes to the guest, Command-Q included. Option is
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
| **Machine > Screen Size**: 1120 × 832, 1920 × 1080, 1920 × 1088, 1680 × 1280, 2048 × 1280 | `--screen 1920x1080` (or `1920x1088`, `1680x1280`, `2048x1280`) | The next Start. Another size than 1120 by 832 needs a 68040, and is off without one. |
| **Machine > Show Display**: Automatic, MegaPixel Display, NeXTdimension | none | The running machine: which screen the window shows. Off without a NeXTdimension board. |
| **Machine > CD-ROM Drive** | `--no-cd-drive` | The next Start. |
| **Machine > Network** | `--no-network` | The next Start. |
| **Machine > Network Speed**: 10 Mb, 100 Mb, 1 Gb, 2.5 Gb | `--network-speed` | The next Start. Off while Network is off. |
| **Machine > Forwarded Ports…** | `--forward-port` | The next Start. |
| **Machine > Sound** | `--no-sound` | The running machine. |
| **Machine > Microphone** | `--no-microphone` | The running machine. |
| **Machine > Shared Clipboard** | `--no-clipboard` | At once. |
| **Machine > Shared Folder** | `--share`, `--share-read-only` | At once. |
| **Machine > Print To** | `--printer`, `--print-folder` | The next print job. |
| **Machine > ATC Sound Fix** | `--no-atc-fix` | The next Start. |
| **Window > 50% Size** to **200% Size** | none | The window: its size in percent of the guest screen (50, 75, 100, 125, 150, 200). A size the Mac's display has no room for is off. |
| **Debug > Log Status** | none | Writes the machine's state, and the reason if it halts, to `~/Library/Logs/MacXT/`. |

The **Disk** menu begins with **New Blank Hard Disk Image…**, which makes an empty hard
disk image of 16 to 2048 MiB, and **Create Bootable OPENSTEP CD Copy…**, which makes a
copy of the OPENSTEP 4.2 User CD image that boots on the 68k machines. The
[user guide](USERGUIDE.md) has the steps for both.

The **Disk** menu, and the CD-ROM and Floppy menus in the toolbar, change what is in the
two drives while the machine runs:

- **Insert CD-ROM Image…** puts an image file in the CD-ROM drive; **Use CD-ROM Drive**
  selects an inserted physical disc, including one in an Apple SuperDrive. Eject a CD
  in the guest's Workspace before replacing it. **Eject CD-ROM** detaches guest media,
  not the physical disc. NeXTSTEP shows an inserted disc after a few seconds.
- **Insert Floppy Disk Image…** puts an image in the floppy drive that the guest can
  write to, **Insert Floppy Disk Image Write-Protected…** one it cannot. **New Blank
  Floppy Disk** makes an empty image of 720 KB, 1.44 MB or 2.88 MB, which NeXTSTEP then
  offers to initialize. **Eject Floppy Disk** takes the disk out.
- **Insert MacXT Tools Disk** puts MacXT's own floppy disk in the drive, write-protected.
  See "The MacXT Tools disk" below.

Ejecting a disk in NeXTSTEP (Disk > Eject in the Workspace) empties the drive here too.
A machine started without the CD-ROM drive gets a disc chosen later at its next Start.

### Physical CD-ROMs and Apple SuperDrive

For a data CD in an Apple SuperDrive recognized by macOS, use **Disk > Use CD-ROM
Drive** or pass its raw device path to `--cd`. No image conversion is needed. Find the
current device identifier in the menu entry: if it says `disk7`, use `/dev/rdisk7`.
The number is an example, not a fixed SuperDrive address; select the current inserted
optical disc, not a hard disk or partition.

```sh
/Applications/MacXT.app/Contents/MacOS/MacXT --rom ~/NeXT/Rev_2.5_v66.BIN \
    --hd ~/NeXT/hd.img --cd /dev/rdisk7
```

This starts an installed hard disk with the physical CD attached read-only. It does
not make the CD bootable or patch it. The guest must support its filesystem and boot
layout. The reader supports 2048-byte data sectors and 2352-byte Mode 1 data extraction.
Its raw-sector decoder rejects Mode 2, and the SCSI target has no audio-CD playback or
track-table commands. Mixed-mode disc compatibility has not been established.

The menu discovers inserted media, not empty drives, and refreshes every three seconds.
If no disc appears, check that macOS recognizes it and wait for the next refresh. Device
identifiers can change when media or drives are reconnected. Before changing a disc,
eject it in the guest's Workspace and wait for MacXT's selection to clear, then eject
it physically from macOS. MacXT does not send a physical tray-eject command.

See the [SuperDrive user guide](USERGUIDE.md#apple-superdrive-and-physical-cd-roms)
for the full workflow and hardware-validation limits.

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

### The network

The machine's Ethernet is on a private network whose gateway is the Mac, and through it
the machine reaches whatever the Mac reaches. It needs no setting up on either side and
no privileges: NeXTSTEP 3.3 with its factory settings configures itself when it starts.

| Address | What it is |
| --- | --- |
| `10.7.4.20` | The machine, named `next`. |
| `10.7.4.1` | The gateway, named `mac`. A connection to it reaches the Mac itself (its loopback address), so `telnet mac 8080` talks to a server running on the Mac. |
| `10.7.4.53` | The name server, which passes queries on to the Mac's. |

TCP connections, UDP and `ping` work from the machine outward. Nothing outside can
connect to the machine, except this Mac through a forwarded port (below), and other machines
on the Mac's own network do not see it.

#### From the Mac to the NeXT

With **Machine > Forwarded Ports…** or `--forward-port 8023:23,8021:21`, programs on this Mac, and on no other computer, reach the NeXT once NeXTSTEP
is up:

```
nc -t 127.0.0.1 8023                                       # log in; or any telnet program
curl -T picture.tiff ftp://me:PASSWORD@127.0.0.1:8021/     # copy a file to the NeXT
curl -O ftp://me:PASSWORD@127.0.0.1:8021/picture.tiff      # and back
```

`nc` shows a few odd characters before the login prompt: they are telnet's own.
NeXTSTEP refuses `root` over the network, and files for a user without a password: set one with
`passwd`. FTP programs must use passive mode, as most do. Without a window the option brings the
network with it, and the NeXT then runs no faster than its own clock.

#### The link's speed

The Ethernet of the real boards is 10 Mb. **Machine > Network Speed** (`--network-speed`)
makes the link 100 Mb, 1 Gb or 2.5 Gb for the next machine started, on all the machines.
Nothing changes in the guest: the boards' Ethernet controller has no setting for a speed,
and NeXTSTEP's own driver is used as it is. What changes is how closely frames follow
one another: the controller takes the next frame no sooner than the longest frame would
last on a wire of that speed, which is 1230 microseconds at 10 Mb and 123, 12 or 4 at the
higher speeds, where it also takes a frame from the network as soon as NeXTSTEP's driver
is ready for it.

How much faster that is was measured with NeXTSTEP 3.3 on a NeXTstation Turbo Color (an
Apple M4 Mac): 8 MiB over one TCP connection between a program in the
machine and one on the Mac, in megabits a second by the machine's own clock and, in
parentheses, by the Mac's.

| Link | To the machine | From the machine | To it, 32 KiB socket buffers | From it, 32 KiB socket buffers |
| --- | --- | --- | --- | --- |
| 10 Mb | 8.2 (39) | 6.8 (27) | 11.4 (52) | 7.1 (29) |
| 100 Mb | 11.3 (50) | 7.1 (28) | 13.8 (68) | 7.1 (29) |
| 1 Gb | 11.5 (52) | 7.1 (28) | 14.0 (70) | 7.3 (30) |
| 2.5 Gb | 11.5 (53) | 7.1 (29) | 14.0 (70) | 7.3 (30) |

In that historical measurement, the guest CPU workload limited further gains above
100 Mb; 1 Gb and 2.5 Gb brought little improvement. It used the former 25 MHz-equivalent
Turbo timing model, not today's 50 MHz budget, and the controller's earlier spacing of
frames (500, 50, 5 and 2 microseconds). By its own clock a NeXTcube measured the
same within a few percent at 10, 100 and 2500. These are recorded results, not current
throughput guarantees.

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
network on finds three services of MacXT at the gateway, `mac` (10.7.4.1): port 3333 for
the web browser, 3334 for System Info's report and 3335 for its Copy, host monotonic
timing and bounded isolated benchmark requests.

#### The web browser

The pages **WebBrowser.app** shows are rendered by WebKit on the Mac, so
today's web works in it.

- Type an address, or words to search for, in the field and press Return. Back,
  Forward and Reload (Stop while a page loads) are buttons and menu commands.
- Click, drag and type in the page as in any window. The arrow keys scroll, or move the
  cursor in a text field; Up and Down scroll by nearly a page.
- A file that a page downloads is saved in `Downloads` in your home folder in NeXTSTEP.
  When a page asks for a file to upload, an Open panel in NeXTSTEP lets you choose it.
- Resizing the window resizes the page. A pop-up menu of a page opens in the page.
- **Live Page** in its menu, on at first, has the Mac show the page itself in the window,
  at the Mac's own speed, detail and colors; the Mac's wheel or trackpad scrolls it. NeXTSTEP
  draws the page while a window is dragged, with NeXT fonts, less smoothing or fewer colors
  than the screen has, and when the mouse is captured (`CaptureGuestPointer`).
- **Text Smoothing** in its menu keeps 100%, 75%, 50% or 25% of the Mac's smoothing of
  text, or none of it (**Off**).
- **Color** in its menu, on a color machine, sets how many colors the Mac sends. See
  below.

The host sends changed regions of the page, with full-frame updates when needed.
Update latency depends on the page, the selected color format and the host and guest
workload; neither immediate updates nor a fixed whole-page transfer time is guaranteed.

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

- the processor and the board, with the processor's
  timing as a MHz equivalent. MacXT counts four clocks to an instruction; it is not a
  measured frequency.
- the memory installed, and the FPU.
- the CPU board's video memory, its screen size and its colors: four grays, or 4,096
  colors.
- the network link's speed, as it is configured and not as measured.
- with a NeXTdimension board, its i860, its video memory, its screen size and its
  colors.

**Refresh** (Command-R) reads the report again. It is of the running machine, not of
what is chosen for the next Start. **Copy** (Command-C) puts the configuration, all
four disk status/results rows, and the latest CPU/disk benchmark output on both
NeXTSTEP's pasteboard and the Mac's clipboard. The guest sends the complete report
as bounded UTF-8 text; neither service runs a command or writes a file.
System Info needs no Internet connection.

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

1920 by 1080, 24-bit RGB in a 32-bit framebuffe

# The same with a 1920 by 1080 screen on the board, in 32-bit color
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin --screen 1920x1080

# And with a 1 Gb Ethernet link
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin --screen 1920x1080 \
       --network-speed 1000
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

1. For a manual floppy boot at the ROM's `NeXT>` prompt, type
   `bfd` and Return; the system it loads continues from
   the CD-ROM. (A turbo machine with a Rev 3.3 ROM needs no floppy disk: typing
   `bsd(1,0,0)sdmach rootdev=sd1` started the installer from the CD-ROM itself.)
2. Answer the installer's questions in the console (1 for English, 1 to install on the
   hard disk, 1 to begin) and press Return when it asks to restart.
3. The machine starts from the hard disk into the graphical installer. Choose the
   packages, click Install, and click Restart when it has finished.

## Running a machine without a window

`--windowless` builds the same machine as the window options and runs it from the
terminal, as fast as the host allows, for a number of guest instructions or the length
of a script of input, and writes the guest's screen to PNG files. Nothing opens on the
screen and nothing is remembered.

```sh
MacXT --windowless --rom Rev_2.5_v66.BIN --hd hd-copy.img --no-cd-drive \
      --instructions 1125000000 --screenshot desktop.png
```

| Option | Meaning |
| --- | --- |
| `--windowless` | Run without a window. `--rom` is required. |
| `--sound-input FILE` | What the guest records: a sound file (WAV, AIFF and others), once, and then silence. Without it a windowless guest records silence; the Mac's microphone is never used. |
| `--sound-output FILE` | Write what the guest plays to this WAV file (44.1 kHz, 16-bit stereo) when the run ends. Time in which the guest plays nothing is left out. |
| `--instructions N` | Stop after N guest instructions (6.25 million are one guest second on the non-turbo machines). |
| `--script PATH` | Run the commands in this file (below), then stop, or go on to `--instructions` if it is given. At least one of the two is required. |
| `--screenshot PATH` | Write the screen to this PNG file when the run ends. |
| `--clock SECONDS` | Start the guest's clock and the disks' clock at this time (seconds since 1970) instead of the Mac's. The guest then reads no host time, so the same options give the same run, picture for picture. |
| `--jit` | Run runs of the 68040's common integer instructions (moves, arithmetic and logic, tests, branches, calls and returns, MOVEM, shifts, bit operations; memory operands included) as compiled AArch64 code (M68K `MC68040BlockCache`; arm64 Macs only). The result is the same, picture for picture; at the end it prints how many blocks were compiled and what share of instructions they ran. See "The JIT" below. |
| `--no-host-routines` | Execute every guest instruction, also the loops MacXT otherwise runs as host code; the result is the same, only slower. For comparison. |
| `--hd`, `--cd`, `--no-cd-drive`, `--floppy`, `--floppy-locked`, `--optical`, `--optical-locked`, `--optical-drive`, `--startup`, `--pv-disk`, `--boot-command`, `--nvram`, `--bridge`, `--forward-port`, `--color`, `--turbo`, `--screen`, `--dimension`, `--i860`, `--no-atc-fix` | As for the window. The hard disk is written in place: use a copy. There is no network, and no sound is played. |

With a NeXTdimension board each picture is two files: the CPU board's screen under the
name given, and the board's screen with `-dimension` before the extension.

A script has one command a line; `#` starts a comment. Key codes and modifier bytes are
hexadecimal, as the NeXT keyboard sends them (modifiers: 01 Control, 02 Shift,
08 Command, 20 Alternate). Input is queued and reaches the guest while it runs, so
follow it with a `wait`.

| Command | Does |
| --- | --- |
| `wait MS` | Run the guest for MS milliseconds of its own time. |
| `move DX DY` | Move the mouse by DX, DY screen pixels (positive DY is down). |
| `down`, `up` | Press or release the left mouse button. |
| `rdown`, `rup` | Press or release the right mouse button. |
| `power` | Press the keyboard's Power key. NeXTSTEP then asks whether to turn the computer off; `key 2a` (Return) says yes in the Workspace, `key 47` (y) on the console. |
| `keydown CODE [MODS]`, `keyup CODE [MODS]` | Press or release a key. |
| `key CODE [MODS]` | Press and release a key. |
| `snap PATH` | Write the screen to a PNG file now. |

```text
wait 120000           # two guest minutes: NeXTSTEP 3.3 is at the Workspace
move -4000 -4000      # the pointer to the top left corner
wait 500
move 600 150
wait 500
snap before.png
```

It prints how the run ended, the instructions run in guest and host time, the
registers, input words consumed, and each picture it wrote. Exit status: 0 when the
budget or the script ran out, the guest switched the machine off, or a diagnostic
stop address was reached; 1 for an option, script or file error; 2 when the machine halted.

### Input and execution diagnostics

Every windowless run reports the keyboard and mouse words acknowledged through the
KMS input-data register. Each pending word counts once, even when read byte by byte;
status reads, repeated reads without new input, monitor replies and overwritten unread
words do not count. The counters survive machine resets. They count device-register
acknowledgments, not host events queued or proof that a guest application acted on them.
The machine API exposes the same counts as `inputStatistics`.

These windowless-only options adapt MacXT2's runtime diagnostics:

| Option | Meaning |
| --- | --- |
| `--trace-registers` | Summarize CPU accesses to motherboard register space at the end of the run, including failed accesses. |
| `--trace-registers-from N` | Enable summaries, recording only instructions numbered N or later. N is a nonnegative decimal count; the first instruction is 0. |
| `--stop-at HEX` | Stop before executing this PC, after interrupt delivery. Print registers and the recent apparent control-flow history. Addresses are 32-bit hexadecimal, with or without `0x`. |
| `--stop-after N` | Arm `--stop-at` and `--log-pc` after N instructions (default 0). This is not an instruction budget and does not enable tracing by itself. |
| `--log-pc HEX` | Print D0–D7, A0–A7 and SR before instructions at this PC. May be repeated; at most 400 hits are printed across all selected addresses. |

A register summary groups by original bus address, guest instruction PC, read/write
and byte width. It prints the first instruction number, access count, failure count
and first six write values. Byte operations used internally to implement a word or
long do not produce duplicate records. Mirrored addresses retain their original
address. Ordinary RAM/ROM accesses, host/debugger accesses outside a CPU step and
DMA are not included; this is not a trace of NeXTdimension or all expansion devices.
The number of distinct summary groups is not capped.

The history retains 48 addresses (24 from/to pairs), oldest first. It treats a
backward PC change or a forward change greater than ten bytes as apparent control
flow. This is a heuristic, not decoded branch tracing. Only populated pairs print,
and the history is dumped when `--stop-at` is reached.

Enabling summaries, a stop address or PC logging selects interpreted single steps:
JIT execution, host routines, idle skipping and delay-loop shortcuts are bypassed
for that run, including before the arming threshold. Without these options the normal
batched execution path remains in use. Keep `--instructions` or a script as a bound
in case the selected PC is never reached. A diagnostic stop ends the script too;
final screenshots, NVRAM saving and the normal run report still take place.

```sh
MacXT --windowless --rom Rev_2.5_v66.BIN --instructions 1000000 \
      --trace-registers-from 1000 --stop-at 0x01001234 --stop-after 1000 \
      --log-pc 0x01005678
```

The addresses above are placeholders: substitute the PCs being investigated.

### The JIT

The JIT compiles runs of the 68040's integer instructions to AArch64 code the first time they
run and reuses them. In the app it is **Boot > Compiled 68040 Code (JIT)**: off until you
tick it, kept with the machine (and with machines you save), and applied at the next Start
like the rest of the Boot menu. On the command line it is `--jit`, windowed or windowless; a
window opened with options has only what they say, so it does not read the saved setting.

It needs an Apple silicon Mac. On an Intel Mac the menu item is off, and where the host gives
no memory that can be both written and executed `--jit` prints "JIT: not available on this
host; interpreting" and runs as before. The signed app carries the `allow-jit` entitlement
this needs.

What was measured, on one Apple silicon Mac, a NeXTstation Turbo Color with the Rev 3.3 v74
ROM and a fixed `--clock`: the host seconds to run the guest up to its Workspace, one run of
each (the machine was not otherwise idle, so read them to about a second):

| Guest and disk | Interpreting | `--jit` |
| --- | ---: | ---: |
| NeXTSTEP 3.3, hard disk (48 guest seconds) | 17.8 s | 10.4 s |
| NeXTSTEP 3.3, SSD (48 guest seconds) | 17.3 s | 10.2 s |
| OPENSTEP 4.2, hard disk (88 guest seconds) | 31.1 s | 18.4 s |
| OPENSTEP 4.2, SSD (56 guest seconds) | 19.4 s | 11.6 s |

On those boots compiled code ran 87 to 92% of the instructions counted (the rest is idle
time the machine skips and loops it runs as host code, with a few instructions left to the
interpreter; JIT.md measured 99% of the instructions the CPU itself executed on the Rev 2.5
boots). Every one of them ended with the same picture as interpreting, and the registers were
compared as well on the OPENSTEP 4.2 SSD boot at 1120 × 832 and at 1920 × 1080. Not compiled: MOVES, bit fields, the
FPU, divides, ADDX/SUBX, writes to the control registers and RTE, which the interpreter
still runs. JIT.md has the history and what each step measured.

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
