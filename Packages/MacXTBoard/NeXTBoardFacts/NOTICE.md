# New type for moved facts

`BoardFacts` is new: it replaces branches on two flags, colour and turbo, that were spread through the machine (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift`, `BoardRegisterIO.swift` of `Packages/MacXTMachine`, MacXT 7e4732b). The values those branches chose between are now in the NeXTcube and NeXTstation modules; the machine's behaviour is unchanged. The type is MacXT's own and corresponds to no hardware or manual. Original MIT copyright retained in LICENSE.
