# Legacy extraction

Copied from MacXT, local baseline commit 2543253. Source filenames and hashes are in PROVENANCE.json. Retains existing compatibility behavior and limitations; not a clean-room implementation. Access control, imports and explicit dependency boundaries are adapted. Original MIT copyright retained in LICENSE.

# Moved source

`DimensionSlot.swift` holds what MacXT's machine did around the board until the reorganisation of MacXTCore: the host address decode and the byte access to the slot's chip from `NeXTBus.swift`, and the i860 catch-up, the batch limit and the two refusals from `NeXTMachine.swift` and `NeXTBus.swift` (`Packages/MacXTMachine/Sources/MacXTMachine/`, MacXT 300f25c). Behaviour is unchanged: the rules became `DimensionBoard.address(forHost:)`, `isRegister`, `isSlotChip`, `hostByte`, `setHostByte`, `Dimension.fitted`, `DimensionUnfit` and `DimensionPace`, and the machine calls them. `DimensionScreen.swift` gained the form of `describingScreen` for bytes in memory, which was three lines of `NeXTBus.init`. No NeXT manual for the board or the NextBus is held; the rules are specified in CLEANROOM_II.md, section 5, and CLEANROOM_SPEC.md, sections 3.14–3.16, and tested by `SlotTests.swift`.
