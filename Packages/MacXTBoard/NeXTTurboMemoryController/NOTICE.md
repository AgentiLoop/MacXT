# Legacy extraction

Moved from MacXT's TMC.swift: the turbo boards' memory controller registers at $02200000 (system control 1, control, NMI, video interrupt and timing). ScreenSize from NeXTdimension was replaced by an optional width/height pair so the package has no dependencies. Only access control changed (public API for the board). Retains existing behavior and limitations; not a clean-room implementation. Original MIT copyright retained in LICENSE.

The registers' starting values were settled again in December 2026 from what the ROM and the two systems read and write: CLEANROOM_SPEC.md, "Evidence".
