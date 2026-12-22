# N11Clock — Behavioural Specification

Subject: `Packages/MacXTPlus/N11Clock/`, library product `N11Clock`.

MacXT uses the i860 XP (`.n11`) exclusively. MacXTMachine assigns the
NeXTdimension scheduler budget from the configured main CPU clock:

| Main CPU | Standard | Turbo |
|---|---|---|
| 68040 | 25 MHz | 33 MHz |
| 68060 | 50 MHz | 66 MHz |

These are scheduler budgets, not cycle-accurate hardware timing. During non-Turbo
68060 ROM boot, the main CPU temporarily uses 25 MHz while the board retains its
configured 50 MHz budget.

## Interface

- `N11Clock.name(megahertz:)` returns `i860 XP (N MHz)` for the supplied rate.
- `N11Clock.fit(_:)` resets the board CPU to `.n11` and enables compiled traces.
  It preserves `instructionsPerMicrosecond`; MacXTMachine owns that setting.

The module has no model selector or model-specific clock defaults. App menus show
the rate derived from the configured CPU and Turbo setting. Saved legacy choices
cannot select a different processor. `--i860 xp` is optional; other values are refused.

## Files

- `Sources/N11Clock/N11Clock.swift`: labels and XP setup.
- `Tests/N11ClockTests/N11ClockTests.swift`: clock preservation across setup and
  resets for 25, 33, 50 and 66 MHz; XP identity and compiled traces.
- `LICENSE`, `NOTICE.md`, `PROVENANCE.json`: licensing and source provenance.

The target and test target are declared in `Packages/MacXTPlus/Package.swift`.
Dependencies are `I860` and `NeXTdimension`.
