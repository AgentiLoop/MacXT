# OpticalECC — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/OpticalECC/` (library product `OpticalECC`), the
cross-interleaved Reed-Solomon code used for NeXT magneto-optical disk sectors.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, interfaces and algorithms only. It contains no source code.

Scope of evidence: derived by reading `Sources/OpticalECC/ReedSolomon.swift` (MacXT HEAD
5defc07) and the package's test file. The sector layout and correction counts are those the
NeXTSTEP optical driver reads back; the decoder is a Peterson-style decoder correcting up to
two byte errors per codeword. Places where the decoder's choice is policy (not forced by the
code's mathematics) are marked **[compat]**.

Notation: GF(2^8) arithmetic; "+" is XOR. α = 2 (the primitive element). Byte arrays are
indexed from 0.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `OpticalECC` and test target `OpticalECCTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice: fixed sector format, not a general codec, not clean-room. |
| `EXTRACTION.json`, `PROVENANCE.json` | 6 each | Source/extracted SHA-256 hashes. |
| `Sources/OpticalECC/ReedSolomon.swift` | 165 | Field tables, multiply/divide, generator, codeword encode/decode, whole-sector encode/decode. |
| `Tests/OpticalECCTests/ReedSolomonTests.swift` | 83 | Swift Testing (includes one opt-in benchmark); see Part 4. |

Consumer: `NeXTOpticalController` calls only `encodeSector` and `decodeSector`.

---

## Part 2 — Public interface (must match exactly)

`public enum ReedSolomon` — a namespace with no cases; all members static.

| Member | Behaviour |
|---|---|
| `multiply(_ a: UInt8, _ b: UInt8) -> UInt8` | 3.1. |
| `divide(_ a: UInt8, _ b: UInt8) -> UInt8` | 3.1. |
| `encode(_ sector: inout [UInt8], offset: Int, step: Int)` | 3.3. |
| `decode(_ sector: inout [UInt8], offset: Int, step: Int) -> Int?` | 3.4. |
| `encodeSector(_ sector: inout [UInt8])` | 3.5. |
| `decodeSector(_ sector: inout [UInt8]) -> Int?` | 3.6. |

---

## Part 3 — Detailed behaviour (ReedSolomon.swift)

### 3.1 Field

GF(2^8) with field polynomial x^8 + x^4 + x^3 + x^2 + 1 ($11D). Exponent table: α^0 = 1;
α^(i+1) = α^i × 2, reduced by XOR with $11D when bit 8 becomes set. Log table: log(α^i) = i
for i in 0…254; log(0) is stored as 0 (never meaningful).

- multiply(a, b): 0 if either is 0; else α^((log a + log b) mod 255).
- divide(a, b): 0 if a is 0; else α^((log a − log b) mod 255). Division by 0 is not
  guarded: because log(0) is stored as 0, divide(a, 0) returns a. **[compat]**
- power(e) = α^(e mod 255).
- Performance: the exponent table may be stored twice over (512 entries, α^(i mod 255)) so
  that log a + log b, and log a − log b + 255, index it with no modulo. The results are the
  same as above.

### 3.2 Code

A codeword has 36 bytes: 32 data bytes followed by 4 check bytes. Codeword byte k (k = 0…35)
is the coefficient of x^(35−k) of the codeword polynomial c(x).

Generator g(x) = (x+1)(x+α)(x+α²)(x+α³) = (x+1)(x+2)(x+4)(x+8)
= x^4 + $0F·x^3 + $36·x^2 + $78·x + $40.

A codeword is addressed inside a larger buffer by `offset` and `step`: byte k is at buffer
index offset + k × step.

### 3.3 encode(sector, offset, step)

Systematic encoding: the check bytes are the remainder of (data polynomial × x^4) divided by
g(x). Equivalent shift-register form: remainder r = [r0, r1, r2, r3] = 0; for each data byte d
(k = 0…31 in order): f = d + r0; shift r left one place (r0 := r1, r1 := r2, r2 := r3,
r3 := 0); then r_t := r_t + f × G_t for t = 0…3 where G = [$0F, $36, $78, $40]. Store r0…r3
at codeword bytes 32…35. Data bytes are not changed.

Check: a codeword whose only nonzero data byte is byte 31 = 1 gets checks
[$0F, $36, $78, $40].

### 3.4 decode(sector, offset, step) → corrected count or nil

1. Syndromes S_j = c(α^j) for j = 0…3 (sum over k of byte_k × α^(j × (35−k))).
2. All four zero: return 0 (no change).
3. D = S0·S2 + S1².
4. If D = 0 (single-error hypothesis):
   - if S0 = 0 or S1 = 0: return nil;
   - X = S1 / S0; require S2 / S1 = X and S3 / S2 = X, else nil;
   - e = log X; require e < 36, else nil;
   - byte (35 − e) += S0; return 1.
5. Else (two-error hypothesis):
   - L1 = (S0·S3 + S1·S2) / D; L2 = (S1·S3 + S2²) / D;
   - collect, in ascending order, every e in 0…35 with X = α^e satisfying X² + L1·X + L2 = 0;
   - require exactly two roots e1 < e2, else nil;
   - X1 = α^e1, X2 = α^e2; Y1 = (S1 + S0·X2) / (X1 + X2); Y2 = S0 + Y1;
   - byte (35 − e1) += Y1; byte (35 − e2) += Y2; return 2.
6. The corrected codeword is not re-checked. **[compat]** On nil, the codeword is unchanged.

### 3.5 encodeSector(sector)

Input: a buffer of at least 1296 bytes whose first 1024 bytes are the data (32 rows × 32).
Output in place: a 36 × 36 byte block in row-major order (row r occupies bytes 36r…36r+35).

1. Spread the rows: for r = 31 down to 1, copy bytes [32r, 32r+32) to [36r, 36r+32). Row 0
   stays in place. (Bytes in row columns 32–35 and rows 32–35 hold stale content until
   step 2/3 overwrite them.)
2. Column codes: for column c = 0…31, encode with offset c, step 36 (data = rows 0…31,
   checks into rows 32…35 of that column).
3. Row codes: for row r = 0…35 (including the four column-check rows), encode with offset
   36r, step 1 (checks into columns 32…35).

### 3.6 decodeSector(sector) → total corrected or nil

1. Rows: for r = 0…35, decode with offset 36r, step 1; add the count, treating nil as 0
   (an uncorrectable row is left for the columns).
2. Columns: for c = 0…31, decode with offset c, step 36; if nil, return nil immediately
   (buffer left partially corrected and not compacted). Add the count.
3. Compact: for r = 1…31 in ascending order, copy bytes [36r, 36r+32) to [32r, 32r+32). The
   1024 data bytes are now at the front; bytes 1024 and up are left as they are.
4. Return the total.

Columns 32–35 (row check bytes) are never column-decoded.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `reedSolomonEncodesAndCorrects` | The single-byte codeword's checks [$0F, $36, $78, $40]; a full sector filled with (i × 7 + 3) mod 256 encodes; four injected byte errors (indices 5, 40, 700, 701) are corrected with total 4 and the original 1024 data bytes are restored; an undamaged encoded sector decodes with total 0. |

| `reedSolomonFieldMatchesSchoolbookArithmetic` | multiply equals carry-less multiplication reduced by $11D for all 65,536 pairs; (a / b) × b = a for every b ≠ 0; a / 0 = a. |
| `reedSolomonCorrectsEveryPairInARow` | Every single error and every pair of errors in one row codeword is corrected (count 1 or 2) and restores the codeword. |
| `reedSolomonBenchmark` | Opt-in (`MACXT_ECC_BENCHMARK=1`): 5,000 sector encodes, clean decodes and two-error decodes with a checksum. |

### Performance requirements

Encode keeps the four remainder bytes in registers (no array shifting) and skips the
multiplications when the feedback byte is 0; decode computes the four syndromes in one
Horner pass over the codeword. Measured on the reference Mac (release, same checksum):
encode 124 → 29.4 ms, clean decode 80.3 → 27.4 ms, damaged decode 81.2 → 27.7 ms.

## Part 5 — Not modelled / limits
Erasure decoding, more than two errors per codeword, configurable code parameters,
re-verification after correction.
