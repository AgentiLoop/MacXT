# Legacy extraction

Copied from MacXT, local baseline commit 2543253. Source filenames and hashes are in PROVENANCE.json. Retains existing compatibility behavior and limitations; not a clean-room implementation. Access control, imports and explicit dependency boundaries are adapted. Original MIT copyright retained in LICENSE.

`DrivelessFloppy.swift` joined later (MacXT c0e424b): the controller of a board with no floppy drive, which was state in MacXTCore's `BoardRegisters.swift` and code in its `BoardRegisterIO.swift`. It is a type of its own here, with its own `Unsupported` error where it used to throw the machine's; behaviour is unchanged. What of it follows the Intel data sheet and what does not is in CLEANROOM_SPEC.md, Part 6.
