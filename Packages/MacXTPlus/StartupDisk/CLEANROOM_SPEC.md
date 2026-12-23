# StartupDisk — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/StartupDisk/` (library product `StartupDisk`):
the choice of the volume a machine starts from (`StartupDisk`), the check of a boot command
(`BootCommand`) and the check of an SSD (`SSDStart`). It decides and
checks; it touches no machine, and only `SSDStart` looks at files.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the three source files and `StartupDiskTests.swift` (MacXT e66237c), and
the places the application calls them.
Manual: none. No NeXT ROM manual is held, so what the ROM does with its boot command is
**[compat]**: where it is kept (bytes 18–29 of the clock chip's RAM, "sd" at cold start:
`Packages/MacXTChips/Clock/CLEANROOM_SPEC.md` 3.2), and what was measured with the Rev 2.5
v66 ROM and is recorded in the sources — `fd` starts the floppy disk, `sd` the first SCSI
disk, `sd -s` starts NeXTSTEP 3.3 single-user, the ROM's `p` command refuses a command of
more than 11 characters, and that ROM does not start from a CD-ROM drive (device type 5;
`DEVELOPMENT_DETAILS.md`). The choice itself, and the SSD are MacXT's own.

---

## Part 1 — File inventory

| File | Lines | Responsibility | Specified in |
|---|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `StartupDisk` and test target `StartupDiskTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Foundation only. | — |
| `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | MIT licence; where the code came from. | — |
| `Sources/StartupDisk/StartupDisk.swift` | 58 | `StartupDisk`: the four choices, their names, the boot drive and the SCSI IDs. | 2.1, 3.1 |
| `Sources/StartupDisk/BootCommand.swift` | 21 | `BootCommand`: whether a text can be the ROM's boot command. | 2.2, 3.2 |
| `Sources/StartupDisk/SSDStart.swift` | 31 | `SSDStart`: what stands in the way of a start from an SSD. | 2.3, 3.3 |
| `Tests/StartupDiskTests/StartupDiskTests.swift` | 38 | Swift Testing; see Part 4. | — |

## Part 2 — Public interface (must match exactly)

### 2.1 `public enum StartupDisk: String, CaseIterable, Codable, Sendable, Identifiable`

Cases, in this order, with their raw values: `hd` "hd", `ssd` "ssd", `cd` "cd", `floppy`
"floppy". The coded form is the raw value (saved with a machine's setup).

| Member | Behaviour |
|---|---|
| `public var id: String` | The raw value. |
| `public var title: String` | "HD", "SSD (PV root)", "CD-ROM (.iso)", "Floppy". |
| `public var short: String` | "HD", "SSD", "ISO", "Floppy" (for the toolbar). |
| `public init?(option: String)` | Case does not matter: "hd" → `hd`; "ssd" → `ssd`; "cd" or "iso" → `cd`; "floppy" or "fd" → `floppy`; anything else → nil. |
| `public var bootDrive: String` | 3.1. |
| `public func scsiIDs(hardDisk: Bool, cdROM: Bool) -> (hardDisk: Int?, cdROM: Int?)` | 3.1. |

### 2.2 `public enum BootCommand` (no cases)

| Member | Behaviour |
|---|---|
| `public static let longest = 11` | |
| `public static func problem(_ text: String) -> String?` | 3.2. |

### 2.3 `public enum SSDStart` (no cases)

| Member | Behaviour |
|---|---|
| `public static func problem(ssd url: URL?, readOnly: Bool) -> String?` | 3.3. |
| `public static func image(for chosen: URL) -> URL` | 3.3. |

## Part 3 — Detailed behaviour

### 3.1 StartupDisk **[compat]**
`bootDrive`: "fd" for `floppy`, "sd" for the other three. These are the two letters the ROM
reads as its boot device.

`scsiIDs(hardDisk, cdROM)`: which SCSI ID each of the two drives gets, nil for a drive the
machine does not have.

| Choice | cdROM | Hard disk's ID | CD-ROM drive's ID |
|---|---|---|---|
| `cd` | true | 1 if `hardDisk`, else nil | 0 |
| any other, or `cd` with cdROM false | true | 0 if `hardDisk`, else nil | 1 if `hardDisk`, else 0 |
| any | false | 0 if `hardDisk`, else nil | nil |

"sd" starts the first SCSI disk, so a start from a CD-ROM image puts the CD-ROM drive
first and the hard disk after it. An SSD start is a start from the hard-disk place: the
SSD is the machine's hard disk and its PV disk at once (`../PVBlock/CLEANROOM_SPEC.md`, 3.10).

### 3.2 BootCommand
`problem(text)`: the first of these that applies, else nil:
1. More than 11 UTF-8 bytes: "A boot command has at most 11 characters; the ROM keeps no
   more."
2. Any byte below $20 or above $7E: "A boot command is plain ASCII text."

The empty text has no problem: it means that no command is set. Nothing about the words of
the command is checked (a device, then optionally a file and kernel arguments); the ROM
reads it.

### 3.3 SSDStart
`problem(ssd, readOnly)`: the first of these that applies, else nil.
1. There is none: "SSD startup needs an SSD. Choose its ssd.img in the SSD menu, or make one with Disk >
   Convert HD to SSD."
2. It cannot be examined: "Could not read the SSD: " and the system's reason.
3. It is not a regular file, or empty: "The SSD must be a nonempty regular image file."
4. `readOnly`, or the file cannot be written: "SSD startup needs a writable SSD. Turn off Read Only and
   check file permissions."

Its contents are not read. An SSD whose kernel does not have the driver starts all the same, by SCSI.

`image(for:)`: earlier versions made a second file, `bootstrap.img`, and had both chosen. For a file of
that name beside an `ssd.img` the answer is that; for any other the file itself.

### 3.4 How the application uses them
- Making a machine (`EmulatorSession`, the windowless runner): the drives get the IDs of
  `scsiIDs`. The boot command in the clock chip's RAM is then settled in this order: bytes
  kept in a file (`NVStore`) come first; a boot command given for this Start, already passed
  through `BootCommand.problem`, replaces it; otherwise `bootDrive` is stored — in the
  window, when there is no kept file or the choice is `floppy` or `cd`; in the windowless
  runner, when there is no kept file or the choice is anything but `hd`.
- `BootCommand.problem` is asked for `--boot-command`, for the Boot Command panel and for a
  command read from a saved setup (one with a problem is dropped).
- `SSDStart.problem` is asked before an SSD start, when an SSD is chosen and when a setup that
  starts from one is saved; its text is what the user is shown.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `floppyStartsWithFdAndTheRestWithSd` | `bootDrive` of the four choices. |
| `cdStartupPutsTheDriveFirst` | `cd` with both drives: (1, 0); `cd` without a hard disk: (nil, 0); `hd` with both: (0, 1); `floppy` with a CD-ROM drive only: (nil, 0); `ssd` with a hard disk only: (0, nil). |
| `optionSpellings` | "ISO", "cd", "fd", "floppy", "ssd", "hd"; "tape" is nil. |
| `anSSDIsCheckedBeforeAStart` | 3.3, both functions. |
| `bootCommandFitsTheNVRAMField` | "sd -s" and an 11-character command pass; 12 characters and a non-ASCII letter do not; the empty text passes. |

The application's `Tests/MacXTTests/StartupDiskSessionTests.swift` covers 3.4.

## Part 5 — Not modelled
Starting from the network or the optical drive; more than one hard disk; whether the ROM
understands the command.
