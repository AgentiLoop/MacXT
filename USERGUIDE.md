# MacXT user guide

MacXT is a NeXT emulator for the Mac. This guide is for using it: what you need, how to
start a machine, how to install a system, and what each menu does. How it works inside
is in [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md), and the command-line options are
in [COMMAND_LINE.md](COMMAND_LINE.md).

The machine plays its sound on the Mac, is on a network through the Mac, and comes with
a web browser for NeXTSTEP on the MacXT Tools disk. [Sound](#sound), [Network](#network)
and [The web browser](#the-web-browser) below have each.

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

No ROM, operating system or disk image comes with MacXT.

## Get MacXT

Download the signed and notarized **MacXT.app** from
[Releases](https://github.com/AgentiLoop/MacXT/releases/latest) and move it to
Applications, or build it from source. [COMMAND_LINE.md](COMMAND_LINE.md) has both, step
by step.

## Start a machine

1. Open MacXT. The window opens the way you left it and waits.
2. Choose the machine from the first menu in the toolbar. A machine whose ROM file was
   never chosen asks for it once.
3. Choose the hard disk image next to it. **The image is written in place**, so work on
   a copy of anything you want to keep.
4. Put a disc or a floppy disk in from the CD-ROM and Floppy menus if you need one.
5. Press **Start**. **Pause** and **Reset** are beside it.

Click the screen to give it the keyboard and capture the mouse. **Escape releases the
mouse.** Command keys go to the NeXT system, except Command-Q, and Option is the NeXT
Alternate key.

Shut the system down from its Workspace before you quit. While it shuts down, which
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
| NeXTcube with NeXTdimension | Rev 2.5 v66, and the board's EEPROM | 32-bit color on the board's screen |

**My Machines** in the same menu keeps machines you saved under a name with their ROM,
disks, screen size and settings (**Save Current as…**, **Manage Machines…**). **ROM
Files** shows and changes the three ROM files.

## Install NeXTSTEP 3.3

1. **Disk > New Blank Hard Disk Image…** makes an empty image, 16 to 2048 MiB. It never
   replaces an existing file. Answer **Use for Next Start**.
2. Put the installation CD image in the CD-ROM drive (**Disk > Insert CD-ROM Image…**)
   and the boot floppy disk image in the floppy drive (**Disk > Insert Floppy Disk Image
   Write-Protected…**).
3. Choose the NeXTcube and press Start. The ROM finds no system on the empty disk and
   stops at its `NeXT>` prompt. Type `bfd` and Return.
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

## A 1920 by 1080 screen

**Machine > Screen Size > 1920 × 1080** gives the next machine started a 1920 by 1080
screen instead of NeXT's 1120 by 832, under NeXTSTEP 3.3 and OPENSTEP 4.2. Neither your
disk image nor your ROM file is changed for it.

- It needs a 68040, which all the machines in the table have.
- With a NeXTdimension board the big screen is the board's; the MegaPixel Display beside
  it keeps 1120 by 832.
- The **Window** menu sets the window's size in percent. 100% is one point of the Mac's
  display for each pixel of the NeXT screen.

## The NeXTdimension board

Choose **NeXTcube with NeXTdimension**; it asks once for the board's EEPROM image. The
system finds the board, and the Workspace moves to the board's screen in 32-bit color.

A cube with the board has two screens and MacXT has one window, so the window follows
whichever screen was drawn on last. **Machine > Show Display** pins it to one of them.

## Disks while the machine runs

- **Insert CD-ROM Image…** puts an image in the CD-ROM drive, **Use CD-ROM Drive** the
  disc in one of the Mac's own drives, and **Eject CD-ROM** takes it out.
- **Insert Floppy Disk Image…** puts in a floppy disk the system can write to, **Insert
  Floppy Disk Image Write-Protected…** one it cannot. **New Blank Floppy Disk** makes an
  empty one of 720 KB, 1.44 MB or 2.88 MB. **Eject Floppy Disk** takes the disk out.
- Ejecting a disk in the Workspace empties the drive in MacXT too.
- **Machine > CD-ROM Drive** leaves the drive out of the next machine started.
  NeXTSTEP waits about 15 seconds for an empty drive while it starts up.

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

**Disk > Insert MacXT Tools Disk** puts a floppy disk in the drive that holds
**WebBrowser.app** for NeXTSTEP. Start it from the disk or copy it to your Apps folder.
Its pages are rendered by WebKit on the Mac, so today's web works in it; the network
must be on.

Type an address, or words to search for, and press Return. Click, drag and type in the
page as in any window. A file that a page downloads is saved in `Downloads` in your home
folder on the NeXT side.

## Speed

The machine runs as fast as the Mac lets it while it has work to do. **Machine > Real
Speed** holds it to the speed of a 25 MHz machine.

**Machine > Super Charger** makes the next machine you start two (2×) or four (4×) times
as fast in its processor and memory, whichever machine it is. Its clock, its sound and
its disks keep their own time. It is not one of the Turbo machines, which are other
computers with their own ROM.

## Not there yet

- **Known bug:** MacXT can stop working after the machine has sat idle for hours. The
  cause is not known yet. Until it is fixed, shut the system down when you are done
  rather than leaving it running.
- A blank hard disk needs a boot command typed at the ROM monitor, as in the two
  installations above.
- Sound input, for recording. Sound output works.
- On the NeXTdimension board: no video in or out, no JPEG, and one board only.

## More

- [README.md](README.md): what MacXT is, in short, with the credits and the license.
- [COMMAND_LINE.md](COMMAND_LINE.md): getting and building MacXT, every option, the
  network and the web browser in full.
- [DSP_EMULATION.md](DSP_EMULATION.md): the DSP and the ATC Sound Fix.
- [DEVELOPMENT_DETAILS.md](DEVELOPMENT_DETAILS.md): how each part works and what was
  measured, including how the 1920 by 1080 screen came about.
