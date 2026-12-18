# Moved facts and code

The NeXTcube's and NeXTcube Turbo's values, and the 2-bit gray conversion, moved here from the machine (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift` and `BoardRegisterIO.swift` of `Packages/MacXTMachine`, MacXT 7e4732b), where they were the monochrome side of branches on two flags. Values and behaviour are unchanged. No NeXT manual for these boards is held and none was used: CLEANROOM_SPEC.md is their documentation, and marks all of it [compat]. Original MIT copyright retained in LICENSE.
