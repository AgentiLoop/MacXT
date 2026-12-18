# Moved source

`InterfaceChip` moved here from MacXTCore, where it was a private type inside the machine's bus (`Packages/MacXTCore/Sources/MacXTCore/NeXTBus.swift`, lines 69-120, MacXT 0e5636b), together with the slot-register decode `BusMemory.nextBusRegister` (`BusMemory.swift`, lines 28-36, same commit), now `InterfaceChip.slotRegister(at:)`. Only access control and the two static decodes changed; the bus calls them as before. No NeXT manual for the chip is held: CLEANROOM_SPEC.md is its documentation. Original MIT copyright retained in LICENSE.
