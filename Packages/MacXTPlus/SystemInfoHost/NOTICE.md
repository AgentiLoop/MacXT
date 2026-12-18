# Moved source

`SystemInfoServices.swift` came from MacXTCore's `SystemInfo.swift` (`Packages/MacXTCore/Sources/MacXTCore/SystemInfo.swift`, the commit before MacXT 55733d0): the two gateway services moved here and take plain text, and the report about the machine stayed in MacXTCore. `ClipboardRequest.swift` was written here afterwards (MacXT bdd09cd), when the requests of port 3335 became a parser of their own; the bytes on the wire stayed the same. The services and their protocol are MacXT's own and in no manual; CLEANROOM_SPEC.md defines them. Original MIT copyright retained in LICENSE.
