# Re-derived

The block layer (`checked`, `plain(fromChecked:)`) was written again in December 2026 from what the NeXTcube's ROM requires of a block in its power-on test; CLEANROOM_SPEC.md, Part 4, says what that settles and what is assumed (the field's polynomial, the roots, where the check bytes lie). The internals, the arithmetic of a codeword among them, were written again later that month from CLEANROOM_SPEC.md: MacXT's own. Written by someone who had read the Previous emulator's counterpart: not a clean-room implementation. MIT copyright in LICENSE.
