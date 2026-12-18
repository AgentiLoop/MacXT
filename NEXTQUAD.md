# NeXTquad: classic Mac OS on emulated NeXT hardware

Status: **idea / design notes**. No code exists yet. This document records the discussion
about running classic Mac OS directly on MacXT's emulated NeXT board.

## Goal

A new MacXT machine, working name **NeXTquad**: the emulated NeXT hardware (68040 board),
but booted from a Macintosh ROM instead of the NeXT boot ROM, so that classic Mac OS
(System 7.1–7.6 / Mac OS 8.1) runs on the emulated NeXT hardware itself.

This is **not**:

- running a Mac emulator *inside* NeXTSTEP (see "Approaches considered" below), or
- simply embedding Macxine's Quadra 700 as a second machine in MacXT's window.

## Background

- **MacXT** emulates NeXT 68K machines; NeXTSTEP 3.3 and OPENSTEP 4.2 are supported.
- **Macxine** (`../Macxine`) emulates the Macintosh Classic, Classic II and Quadra 700
  (MC68040, 36 MiB RAM, 640×480 colour, EASC sound, SCSI).
- Both projects take their 68K cores from the same **[M68K](https://github.com/AgentiLoop/M68K)**
  Swift package, so the CPU is already common ground.

## Hardware comparison

Taken from the source file and package names in both repositories (the code inside them
has not been reviewed yet).

| Job | Quadra 700 (Macxine `Sources/MacClassicCore`) | NeXT (MacXT `Packages/MacXTBoard`, `Packages/MacXTChips`) |
|---|---|---|
| CPU | 68040 (M68K) | 68040 (same M68K package) ✅ |
| SCSI | `NCR53C96.swift` | `NCR53C90SCSI/ESP.swift` (a close relative) |
| Timers / interrupts | `VIA6522.swift` | `NeXTHardclock`, NeXT interrupt registers |
| Keyboard / mouse | `Egret.swift` + `ADBTransceiver.swift` | `NeXTKMS` (there is also `NeXTADB`) |
| Video | `DAFB.swift` | NeXT framebuffer / `Bt463RAMDAC` |
| Sound | `EASC.swift` | KMS + `NeXTDMA` |
| Clock / PRAM | `RTCParameterRAM.swift` | `MC68HC68T1Clock` |
| Serial | `SCC8530.swift` | `Z8530` ✅ |
| Memory controller | `MemoryControlUnit.swift` | `NeXTTurboMemoryController` |

Only the CPU and the serial chip are the same family on both sides.

### Memory map clash

Mac OS needs RAM at address 0 for its low-memory globals and expects the ROM at a fixed
Mac address. NeXT RAM starts higher and the NeXT I/O lives at different addresses. A
stock Mac ROM therefore will **not** boot on NeXT hardware unmodified.

## Approaches considered

1. **Run a Mac emulator inside NeXTSTEP (the Daydream approach).** As remembered (not
   verified), Daydream was NeXTSTEP software, not a board: it used a real Mac ROM and
   ran Mac OS code directly on the NeXT's 68040 with NeXT replacement drivers, like
   ShapeShifter (Amiga) and Fusion (PC). If a copy can be found it needs no MacXT
   changes and is a good stress test of MacXT's 68040/MMU accuracy. **Rejected for
   NeXTquad**, because the goal is Mac OS on the hardware, not within NeXTSTEP.
2. **Emulate a Mac add-on card on the NeXT side.** NeXT has no NuBus; a Mac card would
   have to be invented as a NeXTbus device with a NeXTSTEP driver. Lots of work, not
   historical. **Not recommended.**
3. **Host Macxine's Quadra 700 as a second machine type in MacXT.** Practical thanks to
   the shared M68K core, but it is just Macxine inside MacXT's window, not Mac OS on
   NeXT hardware. **Not the goal.**
4. **Write a ShapeShifter-style app for NeXTSTEP.** Possible, but essentially rebuilding
   Daydream. **Not the goal.**
5. **NeXTquad: boot a Mac ROM directly on the emulated NeXT board, patched at load time
   so its drivers talk to NeXT hardware.** This is how Basilisk II and ShapeShifter run
   Mac OS on non-Mac machines. **Chosen direction.**

## Can we write our own compatible Mac ROM?

### A full clean-room replacement: very large

A Quadra ROM is not just startup code. It contains most of the Mac Toolbox in 68K code:
QuickDraw, Memory Manager, Resource Manager, Slot Manager, Start Manager, ADB Manager,
SCSI Manager, Sound Manager, the trap dispatcher and more. The System file expects all of
it to be present and patches it at fixed places, so a replacement would have to match that
behaviour closely enough for the real System to accept it. The closest known effort,
ARDI's Executor, took years to reimplement the Toolbox and ran Mac apps without booting
Apple's System. No known clean-room ROM boots a real System 7.

### The practical route: our own boot ROM + the user's Quadra ROM image

Modelled on the "New World" Macs, where the board ROM only starts the hardware and a
separate "Mac OS ROM" file supplies the Toolbox. The **NeXTquad boot ROM** is clean-room,
ours, and can ship with MacXT. The user supplies a legally owned Quadra 700 ROM image.

Boot ROM responsibilities:

1. **Start the NeXT hardware:** reset vectors, memory controller, interrupts, Hardclock,
   framebuffer.
2. **Set up the Mac memory map:** RAM at 0 for the low-memory globals and the Toolbox
   image placed where it expects to be, via the 68040 MMU or a small mapping layer in
   MacXT.
3. **Provide our own drivers for NeXT hardware:**
   - **Disk:** an emulator-trap driver on MacXT's existing `PVBlockDevice` /
     `HostRoutines` for HFS disk images; a real SCSI Manager driver for the ESP later.
   - **Video:** a driver for the NeXT framebuffer (1120×832 greyscale, or colour on the
     colour boards).
   - **Input:** KMS keyboard and mouse events translated into Mac ADB events.
   - **Timers:** Hardclock interrupts standing in for VIA timer ticks.
   - **Sound:** later, through KMS/DMA.
4. **Load and patch the Quadra ROM:** identify the machine type, skip hardware checks that
   would fail, and redirect the code that touches Quadra hardware (VIA, Egret, DAFB, EASC,
   NCR53C96) to our drivers.
5. **Start the System:** enter the Mac startup sequence and boot the System Folder from an
   HFS disk image.

### Why this route

- We write and own the hardware-dependent part, which is the part that must differ on
  NeXT anyway.
- Apple ROM code never ships with MacXT and none of it is copied into ours. The boot ROM
  must be written only from public documentation such as *Inside Macintosh*, *Designing
  Cards and Drivers for the Macintosh Family* and *Guide to the Macintosh Family
  Hardware*. Check against `CLEANROOM_SPEC.md` (not yet reviewed for this purpose).
- Pieces of the Quadra Toolbox could later be replaced one at a time with our own code,
  and could eventually become a fully independent ROM.

## Plan

1. **Read first:** MacXT `Packages/MacXTMachine/Sources/MacXTMachine/MachineTypes.swift`,
   `NeXTMachine.swift`, `NeXTBus.swift` and `CLEANROOM_SPEC.md`; Macxine
   `Sources/MacClassicCore/Quadra700.swift`. Learn how a machine type and ROM plug in.
2. **Milestone 1: minimal NeXTquad boot ROM.** Starts the NeXT board, sets up the Mac
   memory map, shows a test pattern on the NeXT framebuffer.
3. **Milestone 2: trace the Quadra ROM.** Load the Quadra 700 ROM with the mapping in
   place and log every hardware access until it fails. That log becomes the patch and
   driver to-do list.
4. **Milestone 3: drivers.** Disk (emulator trap), video, input, timers, in that order.
5. **Milestone 4: desktop.** Greyscale NeXT display running System 7.1–7.6 / Mac OS 8.1.
6. **Later:** ESP-based SCSI Manager driver, sound, colour framebuffer, gradual Toolbox
   replacement.

## Effort and risks

- This is a major project, not a quick port.
- The hardest part is reverse-engineering the Quadra ROM's startup and driver hooks;
  nothing in either repo does this yet.
- Macxine's Quadra 700 code is the best reference for what the ROM expects at each step,
  and its `NCR53C96` and `ADBTransceiver` code helps when writing replacement drivers.
- The ROM patches must be clean-room: describe behaviour from public documentation and
  observed hardware accesses, never copy Apple code.
