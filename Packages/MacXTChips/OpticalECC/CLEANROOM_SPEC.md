# OpticalECC — Behavioural Specification (re-derived December 2026)

Subject: the module `OpticalECC` of `Packages/MacXTChips`: the check bytes of a block of the
optical storage processor (`Packages/MacXTBoard/NeXTOpticalController`).

This document replaces the specification that was taken from the earlier code. No manual for
the check bytes of a NeXT optical block is held. Part 4 says what the one guest that uses them,
the NeXTcube's ROM, settles, and what is **[assumed]**.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/OpticalECC/OpticalBlockCode.swift` | The enum `OpticalBlockCode`: what the storage processor uses (3.3). |
| `Sources/OpticalECC/CodewordOfThirtySix.swift` | `CodewordOfThirtySix`, `CodewordPath` and `ByteCorrection`: one row or column, its check bytes, and what is to be changed in it (3.2). |
| `Sources/OpticalECC/GaloisFieldOfBytes.swift` | `GaloisFieldOfBytes`: arithmetic in GF(2^8) (3.1). |
| `Tests/OpticalECCTests` | Part 5. |

It depends on nothing. It follows `SectorErrorCorrection.swift` of MacXT2, which was written from
the NeXTcube ROM's test of the block store (Part 4).

## Part 2 — Public interface

```
public enum OpticalBlockCode {
    public static let plainByteCount = 1024, checkedByteCount = 1296
    public static func addingCheckBytes(to plainBlock: [UInt8]) -> [UInt8]
    public static func removingCheckBytes(correcting checkedBlock: [UInt8]) -> (plainBlock: [UInt8], correctedByteCount: Int)
}
```

## Part 3 — Behaviour

### 3.1 Field

Bytes are elements of GF(2^8): addition is exclusive-or, and multiplication is that of
polynomials over GF(2) modulo x^8 + x^5 + x^3 + x^2 + 1 ($12D) [ECMA-153, G.2.1]. β is the
element 2, and α = β^88 = $69 [the same]; α^0 … α^254 are the 255 non-zero elements.

### 3.2 A codeword

A codeword is 36 bytes c0 … c35: 32 bytes followed by 4 check bytes. As a polynomial
c0·x^35 + … + c35 it has the roots α^126, α^127, α^128 and α^129: ECMA-153's 16 check bytes have
the roots α^120 … α^135 (G.3.1), which makes its generator read the same both ways, and these are
the four in the middle [MacXT's choice by that rule]. In a block its bytes lie along a row or down
a column (`CodewordPath`).

- The check bytes are the remainder of c0·x^35 + … + c31·x^4 divided by
  x^4 + $40·x^3 + $3D·x^2 + $40·x + 1.
- `corrections` answers the bytes to change: none when the four roots hold, one or two when
  changing that many makes them hold, and nil when no such change exists. (With more than two
  bytes wrong it answers nil or, rarely, a wrong one or two.)

How it is worked out: with s0 … s3 the values at the four roots, an error e in byte i adds f·X^k
to sk, where X = α^(35 − i) and f = e·X^126. With d = s0·s2 + s1^2 = 0 there is one error:
s1/s0 = X and f = s0, provided s1·s2 = s0·s3. Otherwise two: their X are the roots of
X^2 + σ·X + π with σ = (s0·s3 + s1·s2)/d, π = (s1·s3 + s2^2)/d, found by trying the 36 places;
the first f is (s0·X2 + s1)/(X1 + X2) and the second is s0 less it. An X that belongs to none of
the 36 bytes is past correction.

### 3.3 A block

A block as the system has it is 1024 bytes, taken as 32 rows of 32. With its check bytes it is
1296 bytes, taken as 36 rows of 36:

- row r of the block is the first 32 bytes of row r of the 36 (r = 0 … 31);
- each of those 32 rows is then a codeword, its check bytes in columns 32 to 35;
- each of the 36 columns so formed is then a codeword, its check bytes in rows 32 to 35.

`addingCheckBytes(to:)` builds this, the rows first. `removingCheckBytes(correcting:)` applies
`corrections` to each of the 36 columns and then to each of the 36 rows, and does so again
until a round changes nothing (eight rounds at most). A row or column past correction is
left; a later round may find it put right by the others. It returns rows 0 to 31, columns 0
to 31, and the number of bytes it changed in columns 0 to 31 (the rows' own check bytes are
not counted; the columns' are).

---

## Part 4 — Evidence

The only guest that reaches this module is the NeXTcube's ROM, in the power-on test that
NeXT's "System Test Error Codes" list as MO Drive ECC Tests 81–86
(`NeXTOpticalController/CLEANROOM_SPEC.md`, 4.2, has the routine; MacXT2 cites it at $0100381A
of Rev 2.5 v66). The ROM never looks at a check byte. It gives the chip 1024 bytes, takes back
1296, changes 40 of them, gives them back, and requires two things: the chip's count is
exactly 36 (code 84), and the 1024 bytes come back as they were (code 86).

What that settles:

- **1024 and 1296.** The sizes the ROM sets on the DMA channel: 32 x 32 and 36 x 36. BYTE's
  first account of the machine (T. Thompson and N. Baran, "The NeXT Computer", November 1988,
  from p. 168) has the larger figure too: what is read from the disk
  goes into "one of two 1296-byte buffers", and the check bytes are an overhead of "30 percent"
  (272 bytes on 1024 are 27).
- **Codewords along rows of 36 and down columns, each putting two bytes right; the rows' own
  check bytes are not counted.** The ROM's damage is single bytes at 1, 50, 100, 200, 777, 890,
  1111 and 1290, and the 32 bytes 533–564, which are seven at the end of row 14 and
  twenty-five at the start of row 15. No column has more than two of them (column 30 has two:
  row 14's and byte 1290 in row 35), so the columns put all 40 right. Four of the 40, row 14's
  columns 32–35, are that row's check bytes: 40 − 4 = 36. Counting them would give 40.

What it does not settle, and is **[assumed]**:

- the field and the four roots: any code of 36 bytes that puts two bytes of a column right passes
  the test. No document of NeXT's that names them was found (searched 24 December 2026). They are
  taken from Standard ECMA-153 (130 mm optical disks "using the Magneto-Optical Effect"), the
  published standard for such disks that is held. Before 24 December 2026 they were $11D and
  α^0 … α^3, which nothing supported either and which MacXT2 and the Previous emulator have. Neither
  choice has been checked against a NeXT optical disk, which MacXT cannot read in any case;
- that the block's own bytes come first in each row and the check bytes last;
- the order within a codeword.

A real disk written by a NeXT drive would settle all three. Nothing in MacXT depends on them
beyond the ROM's test: a disk image holds the blocks without check bytes.

Looked for again on 24 December 2026, with nothing found that names the field, the roots or
where the check bytes lie: the NeXTSTEP 3.3 Developer disc as text; NEXTSTEP 3.3's kernel (its
symbol table has the optical driver, `_odintr`, `_od_fsm` and the rest, and no routine for a
code: of the check bytes there are limits named `_od_maxecc`, 12, and four more, and the
message "excessive ECC errors"); BYTE's article above, which says only that the code is
"robust"; the web and patent texts for Canon's drive and NeXT's chip. What can be found there about 36-byte
codewords for this drive is other emulators' code, which is no source. The three stay
**[assumed]**.

### 4.1 Whether any document online gives the field and the roots

No. Asked once more, late on 24 December 2026, for the values MacXT2 has ($11D and the roots
α^0 … α^3, which MacXT2's own `SectorErrorCorrection.swift` calls assumed) and for any others:
specifications of Canon's OMD-1 drive and of NeXT's optical storage processor, Canon's and
others' patents on product codes for magneto-optical disks, nextcomputers.org, and the
polynomial itself together with "1296" and NeXT. What came back, and why none of it is a source:

| Found | What it has | Why it settles nothing |
|---|---|---|
| Wikiversity, "Reed–Solomon codes for coders" | $11D as a usual choice of primitive polynomial | a general default; nothing of NeXT's |
| ScienceDirect's overview "Optical Disk" | the CD-ROM's code, on the same polynomial | the CD-ROM, not this drive |
| MiSTer's Main_MiSTer, pull request 1463 (NeXT optical images) | NeXT's sector as 1296 bytes, 1024 of data and 272 of check bytes | its codec is described there as a port of the Previous emulator's `rs.c`: the same values from the same place. Not opened |
| "NeXT Optical Discs" (thegogglesdonothing.com, 2010) | that NeXT's own hardware information called the link between drive and board proprietary | no format |
| US patent 5,774,648 and others on optical-disk error control | the ISO formats' CRC and Reed-Solomon codes; product codes of other sizes | not a 36 x 36 block, not NeXT's |

So $11D with roots 0 to 3 is the textbook default that MacXT2 and other emulators took, and
ECMA-153's $12D with α^126 … α^129, which MacXT has, is a published standard for such disks: neither
is known to be what NeXT's chip does, and the ROM's test passes with both. Two things would
settle it, and neither was found online: a specification of NeXT's or Canon's for the storage
processor, or the 1296 bytes of one sector as they lie on a real NeXT optical disk.

---

## Part 5 — Tests

| Test | What it fixes |
|---|---|
| `fieldArithmeticIsThatOfTheDefinition` | Products and quotients against a shift-and-add multiply reduced by $12D. |
| `checkBytesOfALoneOneAreTheGenerator` | The generator behind a lone 1. |
| `everyRowAndColumnOfABlockHasTheFourRoots` | All 72 codewords of a block, checked with other arithmetic. |
| `everyWrongByteOfACodewordIsFound` | All 36 x 255 single errors of a column. |
| `everyTwoWrongBytesOfACodewordAreFound` | Every pair of places in a row, with different and with equal errors. |
| `threeWrongBytesAreNotTakenForFewer` | A row with three errors is past correction. |
| `aBlockKeepsItsRowsAndComesBackWhole` | Where a block's rows lie in the 1296 bytes; four bytes put right, none in a clean block. |
| `theROMsDamageIsPutRightAndCountsThirtySix` | The ROM's block and its damage: count 36, block restored. |
| `whatARowCannotPutRightItsColumnsDo` | Three bytes in one row: count three. |
| `whatNeitherCanPutRightIsLeft` | Three rows of three errors stay; the rest is put right. |
| `theRowsOwnCheckBytesAreNotCounted` | The columns' check bytes count, the rows' do not. |

## Part 6 — Not modelled

Any other block size; telling a block past correction from a corrected one (the count is all
there is); whatever a real optical disk's format has beyond the 1296 bytes.
