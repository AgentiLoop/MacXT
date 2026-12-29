# MacXTMachine

**Based on [Previous NeXT Emulator](https://previous.nextcommunity.net/).**

The emulated NeXT machine itself: a 68040 (`../M68K`) on the bus of one of four boards, the
board's registers and devices, device time, and the run loop. The MacXT app
(`../MacXTCore`) builds a `NeXTMachine`, runs it and shows what it does; it does not reach
inside.

It came out of MacXTCore when that was split into the machine and the app. Before, both
were one module.

## One target, on purpose

Everything an emulated instruction or a device access touches is compiled together, in one
target with `-enforce-exclusivity=unchecked`:

- The 68040 core is generic over its bus and is specialised for `NeXTBus` here.
- The bus holds the board (about 1.4 KB of state) and passes it and main memory `inout`
  to the per-instruction code. Across a module boundary those would be calls that cannot be
  inlined, and run-time exclusivity checks on the machine's stored properties cost about 10%
  of emulation speed.

So a file that belongs on that path is added here, not to a new module. What can be a module
of its own without being on the path already is one (the chips, the board's parts, the
NeXTdimension, the guest patches, the PV disk).

## What is in it

| File | What it is |
| --- | --- |
| `NeXTMachine.swift` | The machine: processor and bus, reset, media |
| `RunLoop.swift`, `WaitLoop.swift` | The batched run loop and the NeXTdimension's pace; the guest's wait loops, passed over exactly |
| `HostInput.swift`, `ShutdownWatch.swift` | Keyboard and mouse on their way to the guest; shutdown detection |
| `MachineAccess.swift` | What the app reads and sets on a machine (the rest of its public interface) |
| `NeXTBus.swift` | The bus: what it is made of, main memory |
| `BusAccess.swift`, `DeviceAccess.swift`, `BusMemory.swift` | What answers at each address; the devices; memory-write functions and picture conversion |
| `BusTime.swift`, `BusHost.swift` | Clocks and device time; the host's side of the devices |
| `BusTiming.swift` | Device time for each instruction, and skipping quiet stretches |
| `BoardRegisters.swift`, `BoardRegisterIO.swift` | The board's devices and glue state; byte decode of the register space |
| `Processor.swift`, `MachineTypes.swift` | `CPUModel`, the 68040 wrapper; `MachineType`, the two error types |
| `RAMPages.swift`, `HostRoutines.swift` | Page write counters for compiled code; guest loops run as host code |
| `LargerScreen.swift`, `BoardClock.swift`, `ProcessorName.swift`, `SSDKernelPatch.swift` | The bus's entry points into GuestPatches (MacXTPlus) |
| `RAMSnapshot.swift` | Which pages those need to search again |

## The four boards

What differs between the NeXTcube, NeXTcube Turbo, NeXTstation Color and NeXTstation Turbo
Color is not written here: `MachineType.facts` takes it from MacXTBoard's `NeXTcube` and
`NeXTstation` modules as one `BoardFacts` value (memory, video address and window, SCR1,
the SCR2 reset value, the retrace source, whether there are
NextBus slots, and so on). The bus and the board registers read it once when they are made.
The colour register decode and the two picture conversions are those modules' too. What
stays here is what is on the path of the guest's drawing: the memory-write functions of the
NeXTcube.

## The NeXTdimension

The rules of the board in its slot are the board's module's too (`NeXTdimension`,
`DimensionSlot.swift`): which host addresses are its own (`DimensionBoard.address(forHost:)`),
which of them are registers and which the slot's chip, how far its i860 runs for the host's
instructions and how long a batch may be (`DimensionPace`), and that it needs a machine with
NextBus slots (`Dimension.fitted`, `DimensionUnfit`). The bus and the machine call these and
keep what is their own: the flags that end a batch, the counters, the bus error and the two
`MachineError` cases with their texts.

## Public interface

`NeXTMachine`, `MachineType`, `CPUModel`, `MachineError`, `NeXTBusError` and
`Processor.Registers`. `NeXTBus`, the board and everything else are internal;
`CLEANROOM_SPEC.md` 2.4 lists every public member. Tests use `@testable import MacXTMachine`.

## Depends on

`../M68K`; MacXTHost (EmulatorAudio, EmulatorMedia, GuestScreen); MacXTChips (Bt463RAMDAC,
Intel82077, MB8795Ethernet, MC68HC68T1Clock, NCR53C90SCSI, SCSITargetKit); MacXTBoard (all
thirteen modules); MacXTDimension (NeXTdimension); MacXTPlus (GuestPatches, PVBlock).

Used by MacXTCore and by the app's tests (`Tests/MacXTTests`).

## Documents

`CLEANROOM_SPEC.md` is the machine half of the application's clean-room specification, moved
here with the code, plus the public interface. Its first section says which parts have been
superseded by module specifications and where the text is known to lag the code.
`NOTICE.md` and `PROVENANCE.json` record where each file came from.

## Tests

`swift test` here runs 34 tests in `Tests/MacXTMachineTests` (conversions, write-function
aliases, the event counter, the input queue, interrupt priority, device-time scheduling, the
screen ROM checksum, and each board's facts as the guest finds them on the bus). Opt-in benchmarks are listed in `../../Documentation/CORE_OPTIMIZATION.md`. Most of
the machine's behaviour is tested through the bus by the app's tests: `swift test` at the top
of the repository.
