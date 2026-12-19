# GuestScreen — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTHost/GuestScreen/` (library product `GuestScreen`): the
size of the guest's screen in pixels, as one value type that the CPU boards, the
NeXTdimension board and the Mac-side display all take.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `ScreenSize` as it stood in the `NeXTdimension` module (MacXT HEAD
5aa9527, `Sources/NeXTdimension/ScreenSize.swift`, lines 4–13), that module's
`CLEANROOM_SPEC.md` (2.1) and `CLEANROOM_II.md` (section 3 and test vector 29), and the
MacXT application's `CLEANROOM_SPEC.md` (3.2, 3.9, 6.2, 6.3, 7, 8.2, 8.4; its sections 3.2
and 3.9 have since moved, numbers unchanged, to MacXTMachine's `CLEANROOM_SPEC.md`). The type moved
here unchanged; only its module changed.

Where the two sizes come from:

| Size | Source |
|---|---|
| 1120 × 832 (`standard`) | No NeXT manual for the displays is held by the project. It is the size the NeXT boot ROMs store in their display description (`MOVE.L #1120,812(A0)`; MacXTMachine `CLEANROOM_SPEC.md` 3.9.2), the turbo boards' display timing counts (horizontal $118 = 1120 / 4, vertical $340 = 832; NeXTTurboMemoryController `CLEANROOM_SPEC.md` 3.1) and the size the NeXTdimension's Window Server driver pushes (`PEA 832; PEA 1120`; NeXTdimension `CLEANROOM_SPEC.md` 3.11). |
| 1920 × 1080 (`hd`) | Not NeXT's: MacXT's own larger screen. What it takes to make the guest use it is specified, marked **[compat]**, in MacXTMachine `CLEANROOM_SPEC.md` 3.9 (CPU boards) and NeXTdimension `CLEANROOM_SPEC.md` 3.11 (the board). |

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `GuestScreen` and test target `GuestScreenTests` of `Packages/MacXTHost/Package.swift` (tools 6.0, macOS 14+). No dependencies, not even Foundation. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the type came from. |
| `PROVENANCE.json` | 7 | The file it was taken from and that file's SHA-256. |
| `Sources/GuestScreen/ScreenSize.swift` | 18 | The `ScreenSize` value type. |
| `Tests/GuestScreenTests/ScreenSizeTests.swift` | 23 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

`public struct ScreenSize: Hashable, Codable, Sendable`

| Member | Behaviour |
|---|---|
| `public let width: Int`, `public let height: Int` | Pixels shown, across and down. |
| `public init(width: Int, height: Int)` | Stores both as given; no checks. |
| `public static let standard` | 1120 × 832. |
| `public static let hd` | 1920 × 1080. |
| `public static let hd1088` | 1920 × 1088. |
| `public static let wide1280` | 2048 × 1280. |
| `public static let mid1280` | 1680 × 1280. |
| `public static let all: [ScreenSize]` | `[standard, hd, hd1088, wide1280, mid1280]`, in that order: the sizes MacXT offers. |
| `public var name: String` | 3.2. |
| `public var option: String` | 3.2. |

---

## Part 3 — Detailed behaviour

### 3.1 Value
Two integers. Equality and hashing are by both fields. Any pair can be built; `all` is only
the list offered in menus and on the command line, and consumers decide what they accept
(the app turns a stored size that is not in `all` into `standard`; MacXT `CLEANROOM_SPEC.md`
6.3).

### 3.2 Names
- `name` = width, a space, U+00D7 (×), a space, height: "1120 × 832", "1920 × 1080". Shown
  in the Screen Size menu (MacXT `CLEANROOM_SPEC.md` 8.2).
- `option` = width, the letter `x`, height: "1120x832", "1920x1080". Matched against
  `--screen` (MacXT `CLEANROOM_SPEC.md` 6.2).
Both use plain decimal digits with no grouping.

### 3.3 Stored form **[compat]**
The `Codable` form is the synthesised keyed one with the two keys `width` and `height`
(JSON `{"width":1920,"height":1080}`). Saved machines hold it (`MachineSetup.screen`, MacXT
`CLEANROOM_SPEC.md` Part 7), so the keys must not change.

### 3.4 What is not here
Everything a size implies for a particular board stays with that board: row pixels and
video memory for the CPU boards (`BusMemory`, `HDScreen`), row pixels, video memory and
memory banks for the NeXTdimension (`DimensionBoard`, in `DimensionScreen.swift`), and the
window scales (the app's extension in `MetalDisplay.swift`).

### 3.5 Consumers
`NeXTdimension` (`DimensionBoard`, `Dimension`), MacXTCore (`NeXTBus`, `BoardRegisters`,
`BusMemory`, `NeXTMachine`, the session, setup, menus, display and the windowless runner).
`BoardRegisters` and `BusMemory` no longer import `NeXTdimension` to name a screen size.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `screenSizesAndTheirNames` | `standard` and `hd` values; `all` and its order; `name` and `option` of both; `option` of 2048 × 1100. |
| `screenSizeIsStoredAsWidthAndHeight` | JSON keys `width` and `height` when encoding `hd`; decoding `{"width":1120,"height":832}` gives `standard`. |
| `screenSizesHashByValue` | Equal sizes are one element of a set. |

## Part 5 — Not modelled
Pixel depth, refresh rate, row stride and physical size: none of them is part of a
`ScreenSize`.
