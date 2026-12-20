# N10Clock — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/N10Clock/` (library product `N10Clock`): which
i860 a NeXTdimension board is given and how fast it runs.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `N10Clock.swift` and `N10ClockTests.swift` (MacXT e66237c) and the three
places the application calls it.
Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C,
for the one hardware fact used: the processor issues one instruction, or one aligned pair in
dual-instruction mode, a clock cycle, so a clock of N MHz is N instructions a microsecond.
The two speeds themselves are MacXT's choice and are marked **[compat]**: the real board ran
an i860 XR at 33 MHz (NeXTdimension `CLEANROOM_II.md`, 4.11: `instructionsPerMicrosecond`
is 33 until this module changes it), and an i860 XP on this board is MacXT's own. N10 and
N11 are the names the `I860` package uses for the XR and the XP; the model switch is the `I860` package's
(`Documentation/N11-model.md` there).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `N10Clock` and test target `N10ClockTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on `I860` (package `I860`) and `NeXTdimension` (package `MacXTDimension`). |
| `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | MIT licence; where the code came from. |
| `Sources/N10Clock/N10Clock.swift` | 23 | `N10Clock`. |
| `Tests/N10ClockTests/N10ClockTests.swift` | 20 | Swift Testing; see Part 4. |

## Part 2 — Public interface (must match exactly)

`public enum N10Clock` (no cases)

| Member | Behaviour |
|---|---|
| `public static func megahertz(_ model: I860Model) -> Int` | 50 for `.n11`, 33 for every other model. **[compat]** |
| `public static func name(_ model: I860Model) -> String` | "i860 XP (50 MHz)" for `.n11`, else "i860 XR (33 MHz)": the model's name, a space, and its `megahertz` in parentheses followed by " MHz". |
| `public static func fit(_ board: Dimension, model: I860Model)` | Part 3. |

## Part 3 — Detailed behaviour

`fit(board, model)`: reset the board's processor as `model` (`board.cpu.reset(model:)`: the
processor is as after its RESET pin, with that model's registers and rules), then
`board.instructionsPerMicrosecond := megahertz(model)`. Nothing else of the board changes:
its memory, registers and time stay.

Because it resets the processor, it is called once, after the machine is made and before it
runs. Why 33 and 50: 33 MHz is the speed of the real NeXTdimension's XR. The XP never
shipped on a NeXTdimension, so its 50 MHz is MacXT's own choice (the XR's clock stepped up to
the XP's), and the XP is the model a turbo machine gets when none is named. The clocks are the
same for the 68040 and the 68060 boards: the i860's clock counts instructions to a microsecond
of guest time, which is real time on either.

How the application uses it: `EmulatorSession.build` and the windowless runner call `fit`
for a machine with a board, with the model chosen in the machine's setup or by `--i860 xr|xp`; with none chosen, the XP on
a turbo machine and the XR on any other; the two menus that offer the choice show `name`.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `xrRunsAt50AndXPAt66` | The two speeds and the two names. |
| `fitSetsTheBoardsClock` | After `fit` with `.n11` the board runs 66 instructions a microsecond; after `fit` with `.n10`, 50. |

## Part 5 — Not modelled
Any other clock; a change of model while the machine runs; the real board's 33 MHz as a
choice (it is the board's value when this module is not used).
