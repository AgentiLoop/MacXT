# MacXT, the Mac friendly NeXT emulator


<img width="1986" height="1201" alt="image" src="https://github.com/user-attachments/assets/bf96749d-34d0-498e-9c05-b56f486ab263" />


Native macOS NeXT emulator under construction. **MacXT now officially supports NeXTSTEP
3.3 and OPENSTEP 4.2**, and has a user patch for OPENSTEP 4.2 so that it boots on the 68k
machines. The machine uses the Mac's keyboard and mouse, plays its
sound, has a CD-ROM drive and a floppy disk drive whose disks can be changed while it
runs, is on a network through the Mac, and comes with a web browser for NeXTSTEP whose
pages WebKit renders on the Mac, and with System Info, which shows what the running
machine has. Both are on the MacXT Tools disk. A new blank hard disk has no installed
operating system; see the installation steps in the user guide. Sound output works;
sound input for recording is not implemented.

MacXT's Motorola 68K core comes from **[M68K](https://github.com/AgentiLoop/M68K) by
Todd Bruss**, a separate Swift package distributed under the MIT License.


<img width="1986" height="1200" alt="image" src="https://github.com/user-attachments/assets/08c30466-48e4-4a82-a692-9e6028ec43d2" />


New to MacXT? The [user guide](Documentation/USERGUIDE.md) starts from nothing: what you need, starting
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

[COMMAND_LINE.md](Documentation/COMMAND_LINE.md) has each of the three step by step.


### Supported systems

- **NeXTSTEP 3.3.** Installs from its CD image and boot floppy disk.
- **OPENSTEP 4.2.** MacXT has a user patch for 68k booting: **Disk > Create Bootable
  OPENSTEP CD Copy…** makes a copy of the OPENSTEP 4.2 User CD image that boots on the
  68k machines. The tool accepts only the verified 512,180,224-byte User CD layout,
  with its expected backup disk label and m68k boot loader. Your image is not changed.

The [user guide](Documentation/USERGUIDE.md) has the steps for both.

Bootstrap + SSD pairing

Keep `bootstrap.img` and `ssd.img` from the **same conversion** together in one folder.
In either SSD image picker, choose either file: MacXT automatically selects its companion
and assigns both roles correctly. A missing companion clears the old selection rather
than leaving an image from another folder attached. Choose **Startup: SSD** to boot the
pair; selecting files does not restart a running guest.

Before SSD startup, MacXT rejects missing or empty images, directories, reversed roles,
different folders, the same file (including symlinks or hard links), and a read-only SSD.
Do not mix a NeXTSTEP bootstrap with an OPENSTEP SSD, or combine separate conversions.
These are **file-selection checks, not proof that the image contents belong together**
and not verification of a completed guest boot.

**Machine > Save Current as…** saves both image paths and the HD/SSD startup choice with
the machine. A pair that fails validation cannot replace a named machine or the last
remembered setup. Selecting a saved machine or reopening MacXT restores both paths and
rechecks the files; SSD startup checks them again. No permanent “verified” flag is trusted.
If files were moved or removed, select either image from the pair's new folder and save
again. The last setup is remembered automatically and waits for Start on launch.
Standalone PV data disks without a bootstrap remain supported when startup is HD.

These persistence safeguards require a build containing this change; updating these
docs does not update an already downloaded app. Keep backups and shut down inside the
guest before quitting or switching disks. SSD startup remains experimental.

### 

### What works

- **Machines.** NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color.
  The non-turbo machines use the Rev 2.5 v66 ROM, the turbo machines a Rev 3.x ROM (v74
  was tested).
- **Color.** 12-bit color on the color stations, and 24-bit RGB color in a 32-bit
  framebuffer on a NeXTcube with a NeXTdimension board.
- **Larger screens** on all four machines and on the NeXTdimension board, under NeXTSTEP 3.3 and
  OPENSTEP 4.2: 1920 × 1080, and 1920 × 1088, 1680 × 1280 and 2048 × 1280, whose heights are whole
  64-pixel tiles to suit the NeXT Dock.
- **Disks.** A hard disk image that is written in place, a CD-ROM drive and a floppy
  disk drive. Discs and floppy disks can be changed while the machine runs.
- **Macintosh (HFS) disks.** NeXTSTEP reads plain HFS volumes through its own Macintosh file
  system, and MacXT gives it the three kinds of media: **floppy disk images** (Disk > New Blank
  Floppy Disk can make an empty Macintosh (HFS) one), **`.iso` CD images** and discs in an
  **Apple SuperDrive**, which show up on the Workspace by their Mac volume names. A CD whose Apple
  partition map counts 512-byte sectors, as Mac OS 8.5's does, is shown to NeXTSTEP with the map
  rewritten in 2048-byte blocks, which is what its driver needs; the disc and your files are not
  touched. Plain HFS only: a disc whose volume is HFS+ (Mac OS X's, some Mac OS 9 discs) is still
  skipped. Tested with the Mac OS 9.2.1 CD image and a Mac OS 8.5 disc in a SuperDrive.
- **Apple SuperDrive physical CD-ROM support.** Read a data CD directly from an Apple
  SuperDrive recognized by macOS, without first making an image. Insert the disc, then
  choose **Disk > Use CD-ROM Drive** and the drive's entry. The guest sees a read-only
  CD-ROM, and a Macintosh (HFS) disc mounts like an image. Eject in the guest's Workspace before changing discs; physical ejection is a
  separate macOS operation. See [the SuperDrive guide](Documentation/USERGUIDE.md#apple-superdrive-and-physical-cd-roms)
  for setup, limits and troubleshooting.
- **Sound.** What NeXTSTEP plays is heard on the Mac. The machine has its DSP (a Motorola DSP56001),
  which NeXTSTEP uses to decompress sounds, and the ATC Sound Fix for the ones NeXT's
  own decoder leaves silent.
- **Network.** The machine is on a private network whose gateway is the Mac, with
  nothing to set up: NeXTSTEP 3.3 configures itself on it. Machine > Network Speed makes
  the Ethernet link 100 Mb, 1 Gb or 2.5 Gb instead of the 10 Mb of the real boards.
- **A web browser for NeXTSTEP** (`Guest/WebBrowser`), whose pages WebKit renders on
  the Mac. Disk > Insert MacXT Tools Disk puts it in the floppy disk drive. Written by
  Todd Bruss. Its Color menu sends the page in 256 or 4,096 colors, and on a
  NeXTdimension screen in thousands or millions; its Text Smoothing menu sets how much
  of the Mac's smoothing of text is kept.
- **System Info for NeXTSTEP** (`Guest/SystemInfo`), on the MacXT Tools disk too. It
  shows the running machine's processor, board, memory, FPU,
  video memory, screens with their colors (and the NeXTdimension's i860 XP) and network link speed, and its Copy command
  puts the report on the NeXT pasteboard and on the Mac's clipboard.
- **Verbose or graphical boot.** The Boot menu shows the system's startup as text
  (Verbose, the default) or as NeXT's startup panel (Graphical), on NeXTSTEP 3.3 and
  OPENSTEP 4.2. It is kept in the machine's NVRAM and applies at the next Start. The
  Super Charger setting is gone: it got in the way of the graphical boot. See
  [the user guide](Documentation/USERGUIDE.md#verbose-or-graphical-boot).
- **JIT.** On Apple silicon Macs, MacXT can run the 68040's integer instructions as
  compiled AArch64 code: **Boot > Compiled 68040 Code (JIT)**, kept with the machine and applied
  at the next Start (or `--jit` on the command line). The machine behaves the same: the same picture and registers as interpreting on every boot checked. NeXTSTEP 3.3
  and OPENSTEP 4.2 started about 1.7 times as fast with it (OPENSTEP 4.2 from the SSD:
  11.6 s of Mac time against 19.4 s). See [COMMAND_LINE.md](Documentation/COMMAND_LINE.md#the-jit)
  for the figures and how they were taken, and [JIT.md](Documentation/JIT.md) for what is compiled.
- **Faster boards.** The non-Turbo boards run at a 50 MHz equivalent and the Turbo boards at
  66 MHz, and NeXTSTEP 3.3 and OPENSTEP 4.2 report those speeds. The Rev 2.5 boot ROM still
  runs its self test at 25 MHz, which it needs. Real Speed is gone: the machine runs flat out,
  and is held to its pace only while a sound plays.
- **Startup disk.** The toolbar's Startup menu starts from the hard disk, the SSD, a CD-ROM
  image (the drive moves to SCSI ID 0) or the floppy disk (the ROM's boot command becomes
  `fd`); `--startup hd|ssd|cd|iso|floppy` on the command line. See
  [the user guide](Documentation/USERGUIDE.md#startup-disk).
- **i860 clock.** The NeXTdimension uses XP (N11) only, matching the configured CPU: 25/33 MHz
  for the 68040 or 50/66 MHz for the 68060 (standard/Turbo). Machine > i860 shows the rate.
- **MacXTPlus.** MacXT's own additions (guest printing, the web browser's Mac side, System Info, the guest patches, the startup disk and more) live in their own package,
  [`Packages/MacXTPlus`](Packages/MacXTPlus/README.md).
- **Boot command.** Boot > Boot Command… (`--boot-command`) sets what the ROM boots, kernel
  arguments included: `sd -s` starts NeXTSTEP single-user. At most 11 characters.
- **NVRAM file and bridged Ethernet.** Machine > NVRAM File (`--nvram`) keeps the NVRAM between
  runs; Machine > Network Connection (`--bridge IF`) puts the Ethernet on a Mac interface.
  Machine > Forwarded Ports (`--forward-port 8023:23,8021:21`) lets this Mac `telnet` into the
  NeXT and copy files to and from it with FTP.
- **Scrolling.** The wheel, or two fingers on a trackpad, scroll what is under the pointer in
  NeXTSTEP, which knows no wheel: MacXT finds its scroller on the screen and works it.
- **Optical disks.** The NeXTcube can have its 256 MB optical disk drive (`--optical FILE`); NeXTSTEP
  writes, ejects and even starts from its disks.
- **Microphone.** Programs in NeXTSTEP record from the Mac's microphone, which is open only while
  they do; Machine > Microphone turns it off.
- **Printing.** NeXTSTEP finds the printer "Mac" by itself; Machine > Print To sends it to one of
  this Mac's printers or to PDF files in a folder.
  See [Printing](Packages/MacXTPlus/PostScriptPrinting/README.md).
- **Clock.** The Workspace shows the Mac's date and time.
- **Machines to pick, and a memory.** The toolbar's first menu lists the machines ready
  made, and the ones you save under a name with their disks and settings. Each ROM file
  is chosen once, in a panel that says which ROM it wants. The window opens the way you
  left it and waits for Start.
- **Menus and options side by side.** Most of what the Machine menu sets, the command
  line sets too: `--color`, `--turbo`, `--dimension`, `--screen 1920x1080`,
  `--network-speed`, `--no-network`, `--no-sound`, `--no-atc-fix` and `--no-cd-drive`,
  with `--rom`, `--hd`, `--cd` and `--floppy` for the files.
  [COMMAND_LINE.md](Documentation/COMMAND_LINE.md) has a table of each menu item with its option.

Click the screen to give it the keyboard and capture the mouse; **Escape releases the
mouse**. While the mouse is captured every key goes to NeXTSTEP, Command-Q included, and Option is the NeXT
Alternate key; with the mouse released, Command-Q quits MacXT. Shut the system down from its Workspace before you quit: the right end of the
toolbar says **Please wait for system shutdown...** while it does, and then **Safe to
quit MacXT**.

How the ATC Sound Fix, the NeXTdimension board and the 1920 by 1080 screen came about
is told at length at the top of [DEVELOPMENT_DETAILS.md](Documentation/DEVELOPMENT_DETAILS.md).

### Build

Requires macOS 14 or later, Swift 6 and Metal.

```sh
swift build -c release    # .build/release/MacXT
swift test
Bundle/make-app.sh        # .build/MacXT.app
```

### More

- [USERGUIDE.md](Documentation/USERGUIDE.md): the user guide. What you need, starting a machine,
  installing NeXTSTEP 3.3 and OPENSTEP 4.2, and the menus.
- [COMMAND_LINE.md](Documentation/COMMAND_LINE.md): downloading the signed app, compiling on the
  command line and building the app; the options and the menus; the MacXT Tools disk
  with the web browser and System Info; and the steps to install NeXTSTEP 3.3 on a new
  hard disk image. The MacXT Tools disk image is included; NeXT ROMs and operating
  system images are not.
- [DSP_EMULATION.md](Documentation/DSP_EMULATION.md): how the DSP56001 is emulated (the DSP56003 package in its
  DSP56001 compatibility mode) and the ATC Sound Fix, with what
  was measured.
- [DEVELOPMENT_DETAILS.md](Documentation/DEVELOPMENT_DETAILS.md): the stories of the ATC Sound Fix,
  the NeXTdimension board and the 1920 by 1080 screen; how each part works, what was
  measured and what is not done; the hardware reference; and the development log cycle
  by cycle.

### Credits

MacXT by Todd Bruss. The [M68K](https://github.com/AgentiLoop/M68K),
[I860](https://github.com/AgentiLoop/I860) and [DSP56003](https://github.com/AgentiLoop/DSP56003)
Swift packages are by Todd Bruss.

### License

Copyright (c) 2026 AgentiLoop.ai, a Logos InkPen LLC company. All rights reserved.

MacXT is proprietary software distributed under the MacXT Software License Agreement:
you may install and use it, in executable form, for your own personal or internal
business use. You may not redistribute, resell, reverse engineer, or create derivative
works of it. It is provided "as is", without warranty of any kind. See
[LICENSE](LICENSE) for the full text.

The M68K, I860 and DSP56003 processor packages MacXT is built on are separate Swift packages,
each distributed under the MIT License.

MacXT ships no NeXT ROM or operating system: you supply your own.

---

Created using [AgentiLoop.ai](https://agentiloop.ai).
