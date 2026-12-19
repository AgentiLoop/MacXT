# Moved facts and code

The NeXTstation Color's and NeXTstation Turbo Color's values, the decode of their colour registers and the 12-bit colour conversion moved here from the machine (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift` and `BoardRegisterIO.swift` of `Packages/MacXTMachine`, MacXT 7e4732b), where they were the colour side of branches on two flags. No NeXT manual for these boards is held and none was used: CLEANROOM_SPEC.md is their documentation, and marks what was fitted to the guests [compat]. Original MIT copyright retained in LICENSE.

# The system control registers and the colour registers' addresses

The two boards' values of system control register 1 and of system control register 2 after a reset were re-derived in December 2026 from the fields the ROMs' own monitor names and from what the guests were measured to need of them (CLEANROOM_SPEC.md 3.5). The colour registers now answer at NetBSD's seven addresses (NeXTstation Color) and at the four the guests were measured to use (Turbo Color), without the repeats through the block; the floppy block's two "identity" bytes, which no guest reads, are gone. The measurements are in `Packages/MacXTMachine/CLEANROOM_SPEC.md`, Part 6. This was done by someone who had read the earlier values and a review of how they resembled the Previous emulator's, so it is not clean-room.
