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
| `Sources/OpticalECC/ReedSolomon.swift` | The enum `ReedSolomon`: what the storage processor uses. |
| `Sources/OpticalECC/Field.swift` | `Field`: arithmetic in GF(2^8) (3.1). |
| `Sources/OpticalECC/Residues.swift` | `Residues`, what eight codewords are at the four roots, `Codeword` and `Fault`: the check bytes, and what is to be changed (3.2). |
| `Sources/OpticalECC/Grid.swift` | `Grid`: a block of 36 x 36 (3.3). |
| `Tests/OpticalECCTests` | Part 5. |

It depends on nothing.

## Part 2 — Public interface

```
public enum ReedSolomon {
    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8
    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8
    public static func encode(_ sector: inout [UInt8], offset: Int, step: Int)
    public static func decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int?
    public static let plainBytes = 1024, checkedBytes = 1296
    public static func checked(_ plain: [UInt8]) -> [UInt8]
    public static func plain(fromChecked checked: [UInt8]) -> (block: [UInt8], corrected: Int)
}
```

## Part 3 — Behaviour

### 3.1 Field

Bytes are elements of GF(2^8): addition is exclusive-or, and multiplication is that of
polynomials over GF(2) modulo x^8 + x^4 + x^3 + x^2 + 1 ($11D). `multiply(a, b)` is the
product. `divide(a, b)` is the element whose product with b is a; `divide(0, b)` is 0 and
`divide(a, 0)` is a (never asked for by this module). With α = 2, α^0 … α^254 are the 255
non-zero elements.

### 3.2 A codeword

A codeword is 36 bytes c0 … c35 found in an array at `offset`, `offset + step`, …: 32 bytes
followed by 4 check bytes. As a polynomial c0·x^35 + … + c35 it has the roots α^0, α^1, α^2
and α^3.

- `encode` writes c32 … c35 so that this holds for the c0 … c31 that are there: they are the
  remainder of c0·x^35 + … + c31·x^4 divided by (x + 1)(x + 2)(x + 4)(x + 8) =
  x^4 + $0F·x^3 + $36·x^2 + $78·x + $40.
- `decode` puts a codeword right in place and answers how many of its bytes it changed: 0 when
  the four roots already hold, 1 or 2 when changing that many bytes makes them hold, and nil,
  with the bytes untouched, when no such change exists. (With more than two bytes wrong it
  answers nil or, rarely, a wrong 1 or 2.)

How it is worked out: with s0 … s3 the values at α^0 … α^3, an error e in byte i adds e·X^k to
sk, where X = α^(35 − i). One error: s1/s0 = s2/s1 = s3/s2 = X and e = s0. Two: their X are the
roots of X^2 + σ·X + π with σ = (s0·s3 + s1·s2)/d, π = (s1·s3 + s2^2)/d, d = s0·s2 + s1^2. An X
that belongs to none of the 36 bytes, or d = 0, is past mending. The check bytes are the four
that bring s0 … s3 to 0.

### 3.3 A block

A block as the system has it is 1024 bytes, taken as 32 rows of 32. With its check bytes it is
1296 bytes, taken as 36 rows of 36:

- row r of the block is the first 32 bytes of row r of the 36 (r = 0 … 31);
- each of the 32 columns so formed is the first 32 bytes of a codeword that runs down the
  column, its check bytes in rows 32 to 35;
- each of the 36 rows is then a codeword, its check bytes in columns 32 to 35.

`checked(plain)` builds this. `plain(fromChecked:)` applies `decode` to each of the 36 rows,
then to each of the 32 columns, leaves alone a row or column for which `decode` answers nil,
and returns rows 0 to 31, columns 0 to 31, with the sum of the counts `decode` answered.

---

## Part 4 — Evidence

The only guest that reaches this module is the NeXTcube's ROM, in the power-on test that
NeXT's "System Test Error Codes" list as MO Drive ECC Tests 81–86
(`NeXTOpticalController/CLEANROOM_SPEC.md`, 4.2, has the routine). The ROM never looks at a
check byte. It gives the chip 1024 bytes, takes back 1296, changes 40 of them, gives them back,
and requires two things: the chip's count is exactly 36 (code 84), and the 1024 bytes come
back as they were (code 86).

What that settles:

- **1024 and 1296.** The sizes the ROM sets on the DMA channel: 32 x 32 and 36 x 36.
- **Codewords along rows of 36 and down columns; the columns that count are the first 32; a
  codeword past mending is left and not counted.** The ROM's damage is single bytes at 1, 50,
  100, 200, 777, 890, 1111 and 1290, each alone in its row of 36, and the 32 bytes 533–564,
  which are seven at the end of row 14 and twenty-five at the start of row 15. Rows first:
  eight rows are put right with one byte each; rows 14 and 15 cannot be. Then the columns: 28
  of the first 32 have one byte wrong (row 15's columns 0–24 and row 14's columns 29–31), and
  the four bytes of row 14 in columns 32–35 are in none of them. 8 + 28 = 36. Counting those
  four as well would give 40. (The 32 columns alone, before the rows, also give 36: none has
  more than two bytes wrong.)

What it does not settle, and is **[assumed]**:

- the field's polynomial ($11D) and the four roots (α^0 … α^3): any code of 36 bytes that
  mends one byte in a row and in a column, and knows a row with seven or more wrong for what
  it is, passes the test. Four check bytes, which 36 − 32 leaves room for, mend two. These are the commonest choices for a
  Reed-Solomon code over bytes; they have not been checked against a NeXT optical disk, which
  MacXT cannot read in any case;
- that the block's own bytes come first in each row and the check bytes last;
- the order within a codeword.

A real disk written by a NeXT drive would settle all three. Nothing in MacXT depends on them
beyond the ROM's test.

---

## Part 5 — Tests

| Test | What it fixes |
|---|---|
| `reedSolomonEncodesAndCorrects` | The check bytes of one codeword ($0F, $36, $78, $40 for a lone 1); where a block's rows lie in the 1296 bytes; four bytes mended, none in a clean block. |
| `reedSolomonMendsTheROMsDamageAndCountsThirtySix` | The ROM's block and its damage: count 36, block restored. |
| `reedSolomonLeavesWhatItCannotMend` | Rows and columns past mending are left; the rest is mended. |
| `reedSolomonFieldMatchesSchoolbookArithmetic` | `multiply` and `divide` against a carry-less multiply reduced by $11D. |
| `reedSolomonCorrectsEveryPairInARow` | Every one and two bytes of a row. |
| `reedSolomonStridedCodewordEquations` | The four roots of an encoded codeword, checked with other arithmetic; every pair of equal errors; three refused. |
| `everyErrorOfOneByteIsFound` | All 36 x 255 of them, from the four values alone. |
| `errorsBeforeTheCodewordAreNotMended` | An X that belongs to no byte, alone and in a pair. |
| `eightCodewordsAreEachTheirOwn` | The four values of eight different codewords at once. |
| `aRowPastMendingIsMendedByItsColumns` | Three bytes in one row: the rows leave them, the columns count three. |
| `reedSolomonBenchmark` | Opt-in (`MACXT_ECC_BENCHMARK=1`). |

## Part 6 — Not modelled

Any other block size; telling a block past mending from a mended one (the count is all there
is); whatever a real optical disk's format has beyond the 1296 bytes.
