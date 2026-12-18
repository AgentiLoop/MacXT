# NVStore — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/NVStore/` (library product `NVStore`): the clock
chip's 32 bytes of RAM, which NeXT's ROM uses as the machine's non-volatile settings, kept
in a file between runs.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `NVStore.swift` and `NVStoreTests.swift` (MacXT e66237c), the places the
application calls it, and the clock chip's specification.
Manual: the 32 bytes are the RAM of the Motorola MC68HC68T1 real-time clock (its data
sheet; the chip is `Packages/MacXTChips/Clock`). What NeXT's ROM keeps in them and the
checksum over them are in no manual the project holds; they are specified, as **[compat]**,
in `Packages/MacXTChips/Clock/CLEANROOM_SPEC.md` 3.2, and this module's check is that
checksum seen from the reader's side. Keeping the bytes in a file is MacXT's own: a real
machine's chip has a battery.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NVStore` and test target `NVStoreTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Foundation only. |
| `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | MIT licence; where the code came from. |
| `Sources/NVStore/NVStore.swift` | 36 | `NVStore`. |
| `Tests/NVStoreTests/NVStoreTests.swift` | 36 | Swift Testing; see Part 4. |

## Part 2 — Public interface (must match exactly)

`public enum NVStore` (no cases)

| Member | Behaviour |
|---|---|
| `public static let size = 32` | The number of bytes. |
| `public static func load(_ url: URL) -> [UInt8]?` | 3.2. |
| `public static func save(_ bytes: [UInt8], to url: URL) throws` | 3.3. |
| `public static func checksumHolds(_ bytes: [UInt8]) -> Bool` | 3.1. |

## Part 3 — Detailed behaviour

### 3.1 The check **[compat]**
`checksumHolds(bytes)`: false unless there are exactly 32 bytes. Take them as sixteen
big-endian 16-bit words and add all sixteen with end-around carry (whenever the sum passes
$FFFF, the part above 16 bits is added back in); true exactly when the result is $FFFF.

The last word (bytes 30 and 31) is the one the writer sets: the complement of the
end-around sum of the first fifteen (Clock specification 3.2), which makes the sum of all
sixteen $FFFF. Bytes that fail it are not handed to the machine: the ROM would refuse them
and start from its own defaults anyway.

### 3.2 load(url)
The file's bytes if it can be read, is exactly 32 bytes long and passes 3.1; otherwise nil
(no file, another length, a failed check). Nothing is thrown and nothing is written.

### 3.3 save(bytes, to: url)
If `bytes` is not 32 long: nothing is written, nothing is thrown, and a file already there
stays as it is. Otherwise the 32 bytes replace the file in one step (written beside it and
moved into place), so a reader never sees part of them; a failure to write is thrown. The
bytes are not checked: what the chip holds is what is kept.

### 3.4 The file
Exactly the 32 bytes as the chip holds them, checksum included, and nothing else: no
header, no version, no name of the machine.

How the application uses it (`EmulatorSession`, the windowless runner; MacXTPlus
`README.md`, "NVRAM file"): with a file chosen, `load` at Start, and bytes that load are
given to the machine in place of the chip's cold-start contents before the boot settings
of that Start are applied; `save` of the machine's 32 bytes when the machine is switched
off, when the guest powers down and at quit.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `savesAndLoadsTheSameBytes` | 32 bytes with "fd" at 18–19 and a right checksum come back from the file as saved. |
| `refusesMissingShortOrBadFiles` | nil for no file, a 31-byte file and a file with one byte changed after signing; `save` of three bytes leaves the file as it was. |

## Part 5 — Not modelled
The clock itself (the chip keeps the time, not the file); more than one machine in a file;
locking against two MacXTs using one file.
