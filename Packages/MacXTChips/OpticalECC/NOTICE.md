# Written after MacXT2

The module was written again on 24 December 2026 after `SectorErrorCorrection.swift` of MacXT2, a
separate project of the same author's that was written from the NeXTcube ROM's test of the block
store and without Previous's source: the order in which check bytes are made (rows, then columns),
the correction by rounds over columns and rows, and what is counted. CLEANROOM_SPEC.md, Part 4,
says what the ROM's test settles and what is assumed (the field's polynomial, the roots, where
the check bytes lie). The versions it replaces were written by someone who had read the Previous
emulator's counterpart, and a review of 24 December 2026 found their parameters, order of steps
and one function's form to be that counterpart's; none of that code is left. MIT copyright in
LICENSE.

The field and the roots were changed again the same day to those of Standard ECMA-153, annex G: the ones before
were MacXT2's and the Previous emulator's, and nothing supported them.

No document online gives NeXT's field or roots (searched again on 24 December 2026;
CLEANROOM_SPEC.md, 4.1, lists what was found and why none of it is a source). ECMA-153's values
are a published standard's, not known to be NeXT's, and are marked assumed.
