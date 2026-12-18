# Moved facts and code

The NeXTstation Color's and NeXTstation Turbo Color's values, the decode of their colour registers and the 12-bit colour conversion moved here from the machine (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift` and `BoardRegisterIO.swift` of `Packages/MacXTMachine`, MacXT 7e4732b), where they were the colour side of branches on two flags. Values and behaviour are unchanged. No NeXT manual for these boards is held and none was used: CLEANROOM_SPEC.md is their documentation, and marks all of it [compat]. Original MIT copyright retained in LICENSE.
