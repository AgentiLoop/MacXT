# Legacy extraction, with the board re-derived

`DimensionExecution.swift` and `DimensionScreen.swift` were copied from MacXT, local baseline commit 2543253; source filenames and hashes are in PROVENANCE.json. They retain existing compatibility behavior and limitations and are not clean-room implementations. Access control, imports and explicit dependency boundaries are adapted. Original MIT copyright retained in LICENSE.

# The board

`Dimension.swift` (the board's memory, registers, ROM and slot chip) was written again in December 2026, and the display's blanking in `DimensionExecution.swift` with it, from NeXT's *NextBus Interface Chip Specification* (1990), the NeXTbus chapter of NeXT's *Writing Loadable Kernel Servers*, the code of NeXT's 68k driver for the board (`ND_MachDriver_reloc`, NeXTSTEP 3.3), and what the board's ROM (version 43), NeXT's i860 kernel and that driver were measured to read and write, with each rule of the earlier code tried without. CLEANROOM_SPEC.md says for each rule which of these it rests on; Part 6 has the measurements. Gone with the earlier code: the flash commands of the ROM, the registers no guest touches, the second ("video") blanking, the busy count of the IIC bus, the bus errors given to the host, memory banks of 4 MiB. It was written by someone who had read the earlier code and a review of how it resembled the Previous emulator's counterpart, so it is not clean-room either.

# Moved source

`DimensionSlot.swift` holds what MacXT's machine did around the board until the reorganisation of MacXTCore: the host address decode and the byte access to the slot's chip from `NeXTBus.swift`, and the i860 catch-up, the batch limit and the two refusals from `NeXTMachine.swift` and `NeXTBus.swift` (`Packages/MacXTMachine/Sources/MacXTMachine/`, MacXT 300f25c): `DimensionBoard.address(forHost:)`, `isRegister`, `isSlotChip`, `hostByte`, `setHostByte`, `Dimension.fitted`, `DimensionUnfit` and `DimensionPace`. `DimensionScreen.swift` gained the form of `describingScreen` for bytes in memory, which was three lines of `NeXTBus.init`. The rules are specified in CLEANROOM_SPEC.md, sections 3.14–3.16, and tested by `SlotTests.swift`.
