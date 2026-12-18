# Moved source

`DSPBoard.swift` moved here from MacXTCore (`Packages/MacXTCore/Sources/MacXTCore/DSPBoard.swift`, MacXT 0e5636b). Behaviour is unchanged. Access control was added, and the board clock is now an argument of `init` (it was read from the machine's bus). The processor is the external DSP package, written from Motorola's manual; what the board does around it is in no manual the project holds and is specified in CLEANROOM_SPEC.md, where each such choice is marked. Original MIT copyright retained in LICENSE.
