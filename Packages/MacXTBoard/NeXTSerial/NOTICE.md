# Moved source

`SerialPorts.swift` is MacXTCore's `SCC.swift` (`Packages/MacXTCore/Sources/MacXTCore/SCC.swift`, MacXT 0e5636b) and `SerialRoutingTests.swift` its `SCCRoutingTests.swift`. The type was called `SCC`, as the Z8530 module's chip is; it is `SerialPorts` here. Behaviour is unchanged: access control, the name and two tests were added. The chip is from Zilog's manual; what the board adds around it is in no manual the project holds and is specified in CLEANROOM_SPEC.md. Original MIT copyright retained in LICENSE.
