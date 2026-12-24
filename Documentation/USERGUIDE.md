# MacXT user guide

MacXT by Todd Bruss. The [M68K](https://github.com/AgentiLoop/M68K),
[I860](https://github.com/AgentiLoop/I860) and [DSP56003](https://github.com/AgentiLoop/DSP56003)
Swift packages are by Todd Bruss.

MacXT is a NeXT emulator for the Mac. This guide is for using it: what you need, how to
start a machine, how to install a system, and what each menu does. How it works inside
is in [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md), and the command-line options are
in [COMMAND_LINE.md](COMMAND_LINE.md).

The machine plays its sound on the Mac, is on a network through the Mac, and comes with
the MacXT Tools disk, which holds a web browser for NeXTSTEP and System Info.
[Sound](#sound), [Network](#network), [The web browser](#the-web-browser) and
[System Info](#system-info) below have each.

## Supported systems

MacXT officially supports two systems:

| System | How it gets onto a hard disk image |
| --- | --- |
| **NeXTSTEP 3.3** | From its installation CD image, with the boot floppy disk that came with the CD. |
| **OPENSTEP 4.2** | From its User CD image, after MacXT's user patch has made a copy of it that boots on the 68k machines. |

An installed disk of either system starts up to the Workspace on every machine in the
table below. That was checked with the 1920 by 1080 screen, and
[DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md) has the results machine by machine.

## What you need

- A Mac with macOS 14 or later.
- **A NeXT ROM image.** Rev 2.5 v66 for the NeXTcube and the NeXTstation Color, a Rev 3.x
  ROM for the turbo machines (v74 was tested).
- **System media you have the right to use.** For NeXTSTEP 3.3 the installation CD image
  and its 1.44 MB boot floppy disk image; for OPENSTEP 4.2 the User CD image.
- For a NeXTdimension board, the board's 128 KiB EEPROM image.

The MacXT Tools floppy disk image is included. NeXT ROMs and operating system images
are not; supply system media you have the right to use.

## Get MacXT

Download the signed and notarized **MacXT.app** from
[Releases](https://github.com/AgentiLoop/MacXT/releases/latest) and move it to
Applications, or build it from source. [COMMAND_LINE.md](COMMAND_LINE.md) has both, step
by step.


## Start a machine

1. Open MacXT. The window opens the way you left it and waits.
2. Choose the machine from the first menu in the toolbar. A machine whose ROM file was
   never chosen asks for it once, and the panel says which ROM it wants.
3. Choose the hard disk image next to it. **The image is written in place**, so work on
   a copy of anything you want to keep.
4. Put a disc or a floppy disk in from the CD-ROM and Floppy menus if you need one.
5. Press **Start**. **Pause** and **Reset** are beside it.

Click the screen to give it the keyboard and capture the mouse. **Escape releases the
mouse.** While the mouse is captured every key goes to the NeXT system, Command-Q included (with the mouse released, Command-Q quits MacXT), and Option is the NeXT
Alternate key.

**Scrolling.** The wheel, or two fingers on a trackpad, scroll what is under the pointer, up and
down and sideways. NeXTSTEP knows no wheel, so MacXT works the scroller beside it: you see the
pointer go there, and come back when you stop. Where there is no scroller with arrows, nothing
scrolls.

**Printing.** Choose Print in any program: the printer "Mac" is there by itself when the network is on.
**Machine > Print To** says where it goes: one of this Mac's printers, or files in a folder, which are
PDF if [Ghostscript](https://www.ghostscript.com) is installed and PostScript if not. See
[Printing](../Packages/MacXTPlus/PostScriptPrinting/README.md).

**Recording.** When a program in the NeXT system records, MacXT opens the Mac's microphone, and closes
it when the recording ends; the first time, macOS asks whether MacXT may. **Machine > Microphone**
turns it off: the program then records silence. The right end of the toolbar says so if the
microphone cannot be used.

**Optical disks.** The NeXTcube (not the Turbo) can have its 256 MB optical disk drive. **Disk > New
Blank Optical Disk…** makes a disk, which takes up room on the Mac only as it fills, and **Insert
Optical Disk Image…** puts one in; with **Machine > Optical Disk Drive** the drive is there without
one. All this is for the next Start, unless the machine was started with the drive. Initialize a new
disk with `disk -i -l NAME /dev/rod0a` as `root` in a Terminal, and always eject a disk in NeXTSTEP
before you quit: only then is all of it written. A disk with a whole system on it can start the
machine: **Boot > Boot Command…**, `od`.

**Switching off.** Quit MacXT or close its window while NeXTSTEP runs, and MacXT offers to shut it down
first: it presses the NeXT's Power key, you answer NeXTSTEP's question with Return, and MacXT quits by
itself when the machine is off. Start and Reset ask the same. **Machine > Press Power Key** presses the
key by itself, and switches the machine on again when it is off. Cutting NeXTSTEP off can damage its disk.

You can also shut the system down from its Workspace. While it shuts down, which
takes some twenty seconds with nothing on its screen, the right end of the toolbar says
**Please wait for system shutdown...**, then **Safe to quit MacXT** once it has powered
itself off; otherwise it says why the machine halted or could not start.

## The machines

| Machine | ROM | Picture |
| --- | --- | --- |
| NeXTcube | Rev 2.5 v66 | four grays |
| NeXTstation Color | Rev 2.5 v66 | 12-bit color |
| NeXTcube Turbo | Rev 3.x (v74 tested) | four grays |
| NeXTstation Turbo Color | Rev 3.x (v74 tested) | 12-bit color |
| NeXTcube with NeXTdimension | Rev 2.5 v66, and the board's EEPROM | 24-bit RGB color in a 32-bit framebuffer |

**My Machines** in the same menu keeps machines you saved under a name with their ROM,
disks, screen size and settings (**Save Current as…**, **Manage Machines…**). **ROM
Files** shows and changes the three ROM files.

## Install NeXTSTEP 3.3

1. **Disk > New Blank Hard Disk Image…** makes an empty image, 16 to 2048 MiB. It never
   replaces an existing file. Answer **Use for Next Start**.
2. Put the installation CD image in the CD-ROM drive (**Disk > Insert CD-ROM Image…**)
   and the boot floppy disk image in the floppy drive (**Disk > Insert Floppy Disk Image
   Write-Protected…**).
3. Choose the NeXTcube and press Start. For a manual floppy boot at the ROM's
   `NeXT>` prompt, type `bfd` and Return.
4. Answer the installer's questions in the console (1 for English, 1 to install on the
   hard disk, 1 to begin) and press Return when it asks to restart.
5. The machine starts from the hard disk into the graphical installer. Choose the
   packages, click Install, and click Restart when it has finished.

A turbo machine needs no floppy disk: at `NeXT>` type `bsd(1,0,0)sdmach rootdev=sd1`.
[COMMAND_LINE.md](COMMAND_LINE.md) has the same steps from the command line, and how far
they were checked.

## Install OPENSTEP 4.2: the user patch for 68k booting

MacXT has a user patch that makes the OPENSTEP 4.2 User CD boot on the 68k machines. It
never changes your CD image: it makes a patched copy.

1. **Disk > New Blank Hard Disk Image…**, and answer **Use for Next Start**. OPENSTEP's
   installer must initialize the new disk.
2. **Disk > Create Bootable OPENSTEP CD Copy…** Choose your OPENSTEP 4.2 User CD image,
   then where to save the copy; MacXT suggests the image's name with `-m68k-boot.iso`.
   Answer **Insert Copy** to put it in the CD-ROM drive.
3. Choose a turbo machine and press Start. At the ROM's `NeXT>` prompt type

   ```
   bsd(1,0,0)sdmach rootdev=sd1
   ```

   and Return. That starts OPENSTEP from the patched CD; install onto the hard disk from
   there.

What the patch does: the copy gets a NeXT disk label at its very start, made from the
backup label that is already on the CD, which names the CD's m68k boot loader and the
kernel `sdmach`. Only the first 7,680 bytes of the copy differ from your image.

The patch takes one image only, the OPENSTEP 4.2 User CD of 512,180,224 bytes with that
backup label and that boot loader. Anything else is refused with "Unsupported CD image"
and no file is written. It does not replace an existing file either.

## Larger screens

**Machine > Screen Size** gives the next machine started a 1920 × 1080, 1920 × 1088,
1680 × 1280 or 2048 × 1280 screen instead of NeXT's 1120 by 832 (the last three have heights
of whole 64-pixel tiles, to suit the NeXT Dock), under NeXTSTEP 3.3 and OPENSTEP 4.2. Neither your
disk image nor your ROM file is changed for it.

- It needs a 68040, which all the machines in the table have.
- With a NeXTdimension board the big screen is the board's; the MegaPixel Display beside
  it keeps 1120 by 832.
- The **Window** menu sets the window's size in percent. 100% is one point of the Mac's
  display for each pixel of the NeXT screen.

## The NeXTdimension board

Choose **NeXTcube with NeXTdimension**; it asks once for the board's EEPROM image. The
system finds the board, and the Workspace moves to its screen: 24-bit RGB color in a
32-bit framebuffer.

A cube with the board has two screens and MacXT has one window, so the window follows
whichever screen was drawn on last. **Machine > Show Display** pins it to one of them.

## Disks while the machine runs

- **Insert CD-ROM Image…** puts an image in the CD-ROM drive; **Use CD-ROM Drive**
  selects a physical disc, including one in an Apple SuperDrive. While the guest is
  using a CD, eject it in the Workspace before replacing it or using **Eject CD-ROM**.
  MacXT's eject controls detach guest media; they do not physically eject the host disc.
- **Insert Floppy Disk Image…** puts in a floppy disk the system can write to, **Insert
  Floppy Disk Image Write-Protected…** one it cannot. **New Blank Floppy Disk** makes an
  empty one of 720 KB, 1.44 MB or 2.88 MB. **Eject Floppy Disk** takes the disk out.
- Ejecting a disk in the Workspace empties the drive in MacXT too.
- **Machine > CD-ROM Drive** leaves the drive out of the next machine started.
  NeXTSTEP waits about 15 seconds for an empty drive while it starts up.

## Apple SuperDrive and physical CD-ROMs

MacXT can use a data CD in an Apple SuperDrive recognized by macOS instead of a CD
image. It reads the disc directly and presents it to NeXTSTEP or OPENSTEP as a
read-only emulated SCSI CD-ROM, not as a USB drive. No image conversion is needed.

1. Connect the SuperDrive to the Mac and insert your data CD. Wait for macOS to
   recognize the inserted media.
2. In MacXT, choose **Disk > Use CD-ROM Drive**, then the drive's entry. The toolbar's
   CD-ROM menu offers the same choice. Entries include the drive name and a device
   identifier such as `disk7`; the list refreshes every three seconds.
3. Start the machine, or insert into its empty CD-ROM drive while it runs. If it was
   started without a CD-ROM drive, the selected disc is used at the next **Start**.
4. Before changing discs, select the CD in the guest's Workspace and choose
   **Disk > Eject** there. Wait for MacXT's CD-ROM selection to clear. Then eject the
   physical disc from macOS, insert the next one, and select its entry in MacXT again.
   Do not remove the disc or unplug the drive while the guest is using it.

**What the menu lists.** Inserted optical media, not empty drive hardware. If it says
**No Disc in a Drive of This Mac**, check that a disc is inserted and recognized by
macOS, then allow the list to refresh. If MacXT reports an opening or reading error,
check the disc and the device selected; an image file remains an alternative. A
remembered device identifier can change, so select the current entry after reconnecting.

**Macintosh (HFS) discs.** A plain HFS disc, such as Mac OS 8.5's or 9.2.1's, mounts on the
Workspace by its volume name, from a SuperDrive or from an `.iso`, as an HFS floppy disk image does.
When the disc's Apple partition map counts 512-byte sectors, MacXT shows NeXTSTEP a copy of the map
in 2048-byte blocks with the partitions on block boundaries (the disc is not changed); without that
NeXTSTEP finds no Macintosh volume and ignores the disc. A volume that is HFS+ (Mac OS X's discs,
some Mac OS 9 ones) is not read by NeXTSTEP and stays skipped.

**Limits.** This is read-only data-disc support, not disc burning or USB passthrough.
The reader handles 2048-byte data sectors and extracts the data from 2352-byte Mode 1
sectors. The raw-sector decoder rejects Mode 2; the emulated CD-ROM has no audio-CD
playback or track-table commands. Mixed-mode disc compatibility has not been established.
The guest must understand the disc's filesystem and boot layout; a readable CD is not necessarily a
bootable one. Physical-drive support does not apply the OPENSTEP boot patch: the
**Create Bootable OPENSTEP CD Copy…** workflow above still uses an image file.

The implementation also discovers media in other macOS optical drives. This does not
guarantee every drive, disc or Mac connection works. The recorded raw-device test used
an attached disk image, not a physical SuperDrive; see
[development details](DEVELOPMENT_DETAILS.md#apple-superdrive-and-host-optical-media).
For `--cd /dev/rdiskN`, see [the command-line guide](COMMAND_LINE.md#physical-cd-roms-and-apple-superdrive).

## Sound

**Sound output works:** what the system plays is heard on the Mac, and **Machine >
Sound** turns it off. Only sound input, for recording, is missing.

**Machine > ATC Sound Fix** is on unless you turn it off. Some sounds that NeXT shipped,
those of the DarkForest demo among them, are silent on NeXT's own decoder, and with the
fix they play. [DSP_EMULATION.md](DSP_EMULATION.md) has the details.

## Network

The machine is on a private network whose gateway is the Mac, and through it reaches
whatever the Mac reaches. NeXTSTEP 3.3 with its factory settings configures itself on it.
Nothing outside can connect to the machine.

- **Machine > Network** leaves the Ethernet connector empty when it is off.
- **Machine > Network Speed** makes the link 100 Mb, 1 Gb or 2.5 Gb instead of the 10 Mb
  of the real boards, for the next machine started.

[COMMAND_LINE.md](COMMAND_LINE.md) has the addresses and what the speeds measured.

## The web browser

**Disk > Insert MacXT Tools Disk** puts a write-protected floppy disk in the drive that
holds **WebBrowser.app** and **SystemInfo.app** for NeXTSTEP, with their source. Start
WebBrowser from the disk or copy it to your Apps folder. Its pages are rendered by
WebKit on the Mac, so today's web works in it; the network must be on.

Type an address, or words to search for, and press Return. **Back**, **Forward** and
**Reload** are buttons and menu commands. Click, drag and type in the page as in any
window. A file that a page downloads is saved in `Downloads` in your home folder on the
NeXT side. A page's own Copy buttons, and **Edit > Copy** (Command-c) for what is selected
in the page, put the text on the NeXTSTEP pasteboard, for any application there.
This needs the WebBrowser of the current MacXT Tools disk.

**Live Page** in the menu (Command-l) is on at first: the Mac shows the page itself in
WebBrowser's window, at the Mac's own speed, detail and colors, also on a monochrome
machine. The Mac's wheel or trackpad scrolls it, the Mac's pointer is seen over it, and
windows and menus in front of it stay in front. Turn it off to have NeXTSTEP draw the page
in its own colors. Copies of WebBrowser from before Live Page still draw it that way:
copy the new one from the MacXT Tools disk.

While a window is dragged, and with any of the choices below that looks other than on the
Mac, NeXTSTEP draws the page. The Mac's wheel or trackpad scrolls it then as well. For the
page itself again choose Mac fonts, 100% and the last of the colors. The menus:

- **Fonts** shows the page in NeXT's Helvetica, Times and Courier without smoothing
  (**NeXT**), or in its own (**Mac**).
- **Text Smoothing** keeps 100%, 75%, 50% or 25% of the Mac's smoothing of text, or none
  of it (**Off**).
- **Color**, on a color machine, sets how many colors the Mac sends: **256 Colors** or
  **4096 Colors**, and on a NeXTdimension screen also **Thousands** and **Millions**. It
  starts with the most there are. Fewer colors are less to send, and more colors are
  closer to the page as the Mac draws it. The Mac sends the page again in the colors
  chosen.

## System Info

**SharedClipboard.app** is on the MacXT Tools disk too. Open it once in NeXTSTEP and choose
**Turn On**: from then on you can paste there what you copied on the Mac, and on the Mac what you
copied there: text, styled text and pictures. The Mac's goes over when you click MacXT's window,
and the NeXT's comes back after Command-C or Command-X and when you leave the window. Open it again
to turn it off, or use **Machine > Shared Clipboard**.

**SystemInfo.app** is on the MacXT Tools disk too. It shows what the machine that is
running has: the processor and the board, the memory, the
FPU, the video memory, each screen's size and colors, the network link's speed, and the
NeXTdimension board if there is one, with its i860 XP processor. The network must be on.

- **Refresh** (Command-R) reads it again. It is of the machine that runs, not of what
  you have chosen for the next Start.
- **Copy** (Command-C) puts the report on the NeXT pasteboard and on the Mac's
  clipboard.

The numbers are the settings of the emulation, not measurements: the processor's MHz is
what MacXT's timing amounts to, and the network speed is the link you chose.

## Speed

The machine runs as fast as the Mac lets it while it has work to do. Device time follows a
50 MHz-equivalent instruction budget on non-Turbo boards and 66 MHz on Turbo boards, and
while a sound plays the machine is held to that budget so that the sound keeps its pace.
This is an instruction-timing model, not cycle-accurate hardware timing.

The Super Charger setting, which made the processor two or four times faster, is gone.
It got in the way of the graphical boot.

## Startup disk

The toolbar's **Startup** menu says what the next Start starts from:

- **HD** (the default): the hard disk image in the HD menu.
- **SSD (PV root)**: the SSD made by the SSD converter (its `ssd.img`; a `bootstrap.img` of an
  earlier version is no longer needed). Experimental.
- **CD-ROM (.iso)**: the disc in the CD-ROM drive, which MacXT puts at SCSI ID 0, ahead of
  the hard disk. A turbo machine with the Rev 3.3 v74 ROM starts the OPENSTEP 4.2 installer
  from the bootable CD copy with nothing typed. The Rev 2.5 v66 ROM does not start from a
  CD-ROM: on the non-turbo machines start from the boot floppy disk instead.
- **Floppy**: the disk in the floppy drive. MacXT sets the ROM's boot command in NVRAM to
  `fd`, so the NeXTSTEP 3.3 boot floppy disk loads without typing `bfd`.

Start refuses a CD-ROM or floppy startup with an empty drive. The choice is remembered
with the machine and takes effect at the next Start, not at Reset.

## Verbose or graphical boot

The **Boot** menu says how NeXTSTEP and OPENSTEP show their startup:

- **Verbose** (the default) shows the text the system writes as it starts: the kernel's
  messages, the disks it finds and the services it starts. It is the one to look at
  when a system does not get as far as the login window or the Workspace.
- **Graphical** shows NeXT's startup panel instead of the text. It was checked with
  NeXTSTEP 3.3 and OPENSTEP 4.2 from a hard disk, and with OPENSTEP 4.2 from an SSD.

The choice is kept in the machine's settings (its NVRAM), as on a real NeXT, and is
remembered with the machine. It takes effect at the next Start, not at Reset.

OPENSTEP 4.2's own startup panel fails on 68k disks as they come off the CD, so the
graphical boot used to leave the screen blank. MacXT now corrects the faulty code as the
system reads it from the disk, in memory only: the disk image itself is never changed.

## The menus

| Menu | What is in it |
| --- | --- |
| **Toolbar** | The machine, the **Startup** menu (above), the hard disk image, the SSD, the CD-ROM and Floppy menus, **Start**, **Pause** or **Resume**, and **Reset**. Its right end says what is worth knowing: how to release the mouse, that the system is shutting down, that it is safe to quit, or why a machine halted or could not start. |
| **Machine** | The machines ready made, **My Machines**, **ROM Files** and **Custom**, which sets the processor, the board and the NeXTdimension board one by one. Then **Screen Size**, **Show Display**, **CD-ROM Drive**, **Network**, **Network Speed**, **Network Connection** (the private network, or bridged to a Mac interface), **NVRAM File**, **Sound** and **ATC Sound Fix**. |
| **Boot** | **Verbose** or **Graphical**: how the system shows its startup (above). **Boot Command…**: what the ROM boots, with kernel arguments, like Mac OS X's boot-args: `sd -s` starts NeXTSTEP single-user. At most 11 characters, the room NVRAM has; empty boots the Startup menu's disk. |
| **Disk** | **New Blank Hard Disk Image…**, **Create Bootable OPENSTEP CD Copy…**, what the CD-ROM drive and the floppy disk drive can do, and **Insert MacXT Tools Disk**. |
| **Window** | The window's size: 50%, 75%, 100%, 125%, 150% or 200% of the NeXT screen. A size the Mac's display has no room for is off. |
| **Debug** | **Log Status** writes the machine's state, and the reason if it halts, to `~/Library/Logs/MacXT/`. |

**Sound** and **Show Display** act on the machine that runs.
**Screen Size**, **CD-ROM Drive**, **Network**, **Network Speed**, **ATC Sound Fix** and
**Boot > Verbose** or **Graphical** and **Boot > Compiled 68040 Code (JIT)** are for the next machine started: press Start again
for them, Reset is not enough.

## The command line

The program inside the app takes options, and with a ROM named it starts the machine at
once:

```sh
/Applications/MacXT.app/Contents/MacOS/MacXT --rom Rev_2.5_v66.BIN --hd hd.img \
    --dimension dimension_eeprom.bin --screen 1920x1080 --network-speed 1000
```

| Option | What it does |
| --- | --- |
| `--rom PATH` | The NeXT ROM image. With it the machine starts at once. |
| `--hd PATH` | The hard disk image, which is written in place. |
| `--cd PATH` | The disc in the CD-ROM drive: an image, or the device of a disc in one of the Mac's drives. |
| `--no-cd-drive` | Omit the empty CD-ROM drive. A disc supplied with `--cd` still attaches a drive. |
| `--floppy PATH`, `--floppy-locked` | The disk in the floppy drive, and the same write-protected. |
| `--color`, `--turbo` | A NeXTstation Color; a NeXTcube Turbo; with both, a NeXTstation Turbo Color. |
| `--dimension PATH` | A NeXTdimension board with this EEPROM image, in a NeXTcube. |
| `--screen 1920x1080`, `1920x1088`, `1680x1280` or `2048x1280` | A larger screen than 1120 by 832. |
| `--i860 xp` | Optional: XP (N11) is always used. Machine > i860 displays the CPU-matched rate: 25/33 MHz for 68040, 50/66 MHz for 68060 (standard/Turbo). No model selector. |
| `--startup hd`, `ssd`, `cd` (or `iso`), `floppy` | The toolbar's **Startup** menu. |
| `--boot-command TEXT` | **Boot > Boot Command…**: what the ROM boots, with kernel arguments (`sd -s` for single-user), at most 11 characters. |
| `--nvram PATH` | **Machine > NVRAM File**: keep the NVRAM in this file between runs. |
| `--bridge IF` | **Machine > Network Connection**: bridge the Ethernet onto a Mac interface. |
| `--forward-port 8023:23,8021:21` | **Machine > Forwarded Ports…**: ports of this Mac that lead to the NeXT's `telnet` and `ftp`. |
| `--network-speed 100`, `1000` or `2500` | **Machine > Network Speed**. |
| `--jit` | **Boot > Compiled 68040 Code (JIT)**: run the 68040 as compiled code on an Apple silicon Mac, about 1.7 times as fast on the starts measured. See [COMMAND_LINE.md](COMMAND_LINE.md#the-jit). |
| `--no-network`, `--no-sound`, `--no-atc-fix` | **Machine > Network**, **Sound** and **ATC Sound Fix** off. |

A window opened with options has what they say and nothing else, and does not change
what MacXT remembers. [COMMAND_LINE.md](COMMAND_LINE.md) has each option in full, with
examples.

## Not there yet

- Sound input, for recording. Sound output works.
- NeXTdimension color display output works. Its separate IIC-connected video chips,
  JPEG path and video DMA are not modelled; only one board is connected, in slot 2.

A new blank hard disk has no installed operating system. The installation procedures
above describe how to boot installation media; a ROM-monitor command is not a universal
requirement for every blank disk and configuration.

The [0.0.6 release notes](https://github.com/AgentiLoop/MacXT/releases/tag/v0.0.6)
report the earlier idle-for-hours stoppage as fixed, confirmed by the maintainer.
That statement is not a claim of a new long-duration test in this documentation review.

## More

- [README.md](../README.md): what MacXT is, in short, with the credits and the license.
- [COMMAND_LINE.md](COMMAND_LINE.md): getting and building MacXT, every option, the
  network, the web browser and System Info in full.
- [DSP_EMULATION.md](DSP_EMULATION.md): the DSP and the ATC Sound Fix.
- [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md): how each part works and what was
  measured, including how the 1920 by 1080 screen came about.
