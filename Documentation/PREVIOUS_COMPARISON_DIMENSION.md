# MacXTDimension comparison: host-interrupt register

## Scope and references

This focused comparison covers control register 1 at $FF800010, not every routine in
MacXTDimension or the separate i860Xp processor package. Previous inspection was explicitly
authorized by the user with “Todd Tango Bruss Alpha.”

- MacXT before this task: `03d6c07`; package `Packages/MacXTDimension`.
- Original reference: `../MacXT_pre2`, commit `c31a12b85dff24fa62e060590020d7450330c795`,
  `Sources/NeXTHardware/Devices/NeXTdimensionBoard.swift:130–146`.
- Previous: local checkout `/tmp/prev-cmp/previous-trunk`,
  `src/dimension/nd_devs.cpp:221–223,302–308`. No Previous implementation was copied.

## Finding and replacement

MacXT's `NeXTdimension/Sources/NeXTdimension/Dimension.swift:206,228` previously stored
and returned the entire written long. Previous's register does the same at the locations
above. MacXT_pre2 instead stores a Boolean host-interrupt request and reads back 0 or 1.

The package specification's section 6.4 (`CLEANROOM_SPEC.md:612`) records only writes of
1 by the i860 and 0 by the host. Those observations support the interrupt bit, not retention
of bits 31–1. Section 3.5 previously described the full storage rule as measured; that
attribution was too broad.

The write now retains only bit 0, following MacXT_pre2. Unused bits read zero. This is an
explicit emulator choice from the user's original reference, not a newly established
hardware fact. A generic register-storage match alone is not proof of copied code.
The existing interrupt mask and reset behavior remain unchanged.

## Verification

- Before the change: all 28 MacXTDimension package tests passed.
- After the change: all 30 package tests passed, including six values for the new
  parameterized register test and an asserted-to-cleared transition test.
- Regression coverage checks long, word and byte readback, the slot alias, the slot
  interrupt status, masking, reset, and a write of 2 clearing a previously asserted request.
  Tests: `NeXTdimension/Tests/NeXTdimensionTests/HostInterruptRegisterTests.swift:6–42`.
- MacXT root suite: 499 tests passed; opt-in tests were exercised separately below.
- `dimensionBootsToTheWorkspace` passed with NEXTSTEP 3.3 and OPENSTEP 4.2, each on a
  NeXTcube with the NeXTdimension board and the standard screen. The harness copies the
  disk image before writing it (`Tests/MacXTTests/DimensionTests.swift:174–176`). Both runs
  found File Viewer, the running NeXTdimension server, an enabled display, paging, and
  the required screen colors (`Tests/MacXTTests/DimensionTests.swift:215–222`).
- Builds emitted warnings in the unchanged i860Xp dependency about `@usableFromInline`
  on `@inlinable` methods. No build or test failed.

No claim is made here that all remaining package behavior has independent provenance,
that other screen sizes or boards were boot-tested in this task, or that matching a
hardware-defined address or bit requires changing it.
