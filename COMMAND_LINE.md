# MacXT on the command line

MacXT is one executable. Double-clicked as **MacXT.app** it opens a window in which you
choose the ROM and disk images from the toolbar. Started from a terminal with options,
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

With `--rom`, the machine starts at once. Without it, the window waits for you to choose
a ROM and press Start; the other options still fill in the toolbar.

| Option | Meaning |
| --- | --- |
| `--rom PATH` | NeXT ROM image, 64 or 128 KiB. Rev 2.5 v66 for the non-turbo machines, a Rev 3.x ROM (v74 was tested) for the turbo machines. |
| `--hd PATH` | Hard disk image at SCSI ID 0, 512-byte blocks. **It is written in place**, so use a working copy. |
| `--cd PATH` | Read-only image at the next SCSI ID, for example the NeXTSTEP 3.3 installation CD image. |
| `--color` | NeXTstation Color instead of the NeXTcube. |
| `--turbo` | NeXTcube Turbo; with `--color`, NeXTstation Turbo Color. Needs a turbo ROM. |
| `--screen 1920x1080` | A 1920 by 1080 guest screen instead of 1120 by 832. Turbo machines only. |
| `--dimension PATH` | NeXTdimension board (32-bit color) with this 128 KiB EEPROM image. NeXTcube only. |

In the window, click the guest screen to give it the keyboard and capture the mouse;
**Escape releases the mouse**. Command keys go to the guest, except Command-Q. Option is
the NeXT Alternate key.

Menus: **Machine > Real Speed** holds the guest to the speed of a 25 MHz machine
(otherwise it runs as fast as it can while it has work to do); **Machine > 1920 × 1080
Screen** and **Machine > Screen** are the menu forms of `--screen` and of choosing
between the MegaPixel Display and the NeXTdimension; **Debug > Log Status** writes the
machine's state, and the reason if it halts, to `~/Library/Logs/MacXT/`.

The right end of the toolbar says why a machine is not running: **Safe to quit MacXT**
once the guest has shut down and powered itself off, otherwise why it halted or could
not start. Pause and Reset are available once a machine has been started.

### Examples

```sh
MacXT=/Applications/MacXT.app/Contents/MacOS/MacXT

# NeXTcube from an installed hard disk
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img

# NeXTstation Turbo Color with a 1920 by 1080 screen
$MacXT --rom Rev_3.3_v74.BIN --hd hd.img --turbo --color --screen 1920x1080

# NeXTcube with a NeXTdimension board
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --dimension dimension_eeprom.bin
```

### Installing NeXTSTEP 3.3 on a new hard disk

This is the sequence that was used to make the disk MacXT is developed with. It was
done by hand, on the NeXTcube with the Rev 2.5 v66 ROM, and is not covered by an
automated test.

```sh
mkfile -n 1g hd.img        # a new, empty 1 GiB hard disk image
$MacXT --rom Rev_2.5_v66.BIN --hd hd.img --cd NeXTSTEP_3.3_user.iso
```

1. The ROM finds no system on the empty disk and stops at its `NeXT>` prompt. Type
   `bsd(1,0,0)sdmach rootdev=sd1` and Return to start from the installation image.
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
