# MacXTHost publication and integration

## Published repositories

- Host: `AgentiLoop/MacXTHost`, `f95149a862475b8bea1664fb6bafc3e6b42b4b70`.
- Chips dependency/docs: `486321e7194f2ec0a58859bc6b33f36577d3c6dd`.
- Dimension dependency/docs: `309a8d0a62f1b92a241f6a6603d806593831c89d`.
- Board public dependency/docs: `2d768e63f2aaa660fa514929d4cc4eea41f73ff0`.

All four remote main hashes were verified against their publication checkouts;
all four working trees were clean. Board's divergent local implementation was
preserved: local updates are `38481e9` and `5b3b5cb`; dependency/docs-only commits
were cherry-picked onto public history in `../MacXTBoardHostPublic`. No force push.
MacXT integration commits are local; the MacXT repository was not pushed.

## External linkage

- `Packages/MacXTCore/Package.swift:13`: `../../../MacXTHost`.
- `Packages/MacXTMachine/Package.swift:12`: `../../../MacXTHost`.
- `../MacXTChips/Package.swift:22`: `../MacXTHost`.
- `../MacXTDimension/Package.swift:17`: `../MacXTHost`.
- `../MacXTBoard/Package.swift:11–12,35`: external path and availability gate.

`swift package show-dependencies --format json` resolved all 31 Host occurrences
in the recursive graph to `/Users/toddbruss/Documents/GitHub/MacXTHost` only.
Log: `/tmp/macxt-host-dependencies.json`. Embedded tracked Host files were removed
in `84030ec` after verifying the source copy and published remote hash. Remaining
ignored build cache in the old directory is not a package or fallback.

## Verification

- Standalone Host `swift test`: 76 reported tests across four test runs
  (3 + 24 + 17 + 32), four optional benchmark skips. Passed.
  Log: `/tmp/macxthost-standalone-tests.log`.
- Two focused new media regression tests passed in 0.001 s.
  Log: `/tmp/macxthost-openedfile-tests.log`.
- Zero case-insensitive excluded-name matches in all 66 public Host filenames and
  contents; four module licenses compared byte-for-byte with source before removal.
- Each consumer build passed, including Board's separate public-history checkout.
- Root app build passed after linking and again after embedded-source removal.
  Logs: `/tmp/macxt-host-link-build.log`, `/tmp/macxt-host-removal-build.log`.
- Root `swift build --build-tests -j 2` passed.
  Log: `/tmp/macxt-host-integration-test-build.log`.
- Root integration `swift test --skip-build` passed on December 26, 2026:
  500 reported tests in 14 suites, 52.042 seconds, exit status 0. The run retained
  the suite's configured skips; it does not establish live-device or guest-boot coverage.
  Log: `/tmp/macxt-host-root-integration-20261226.log`.
  The test slot cleared before launch; no competing suite was started and no other
  session's processes were killed. This result replaces the pending verification
  recorded during extraction and was obtained after external Host linkage.
- No physical optical-media, live audio-device or guest-boot validation performed.

Current behavior comparison and the separate NeXTdimension palette follow-up are
recorded in `PREVIOUS_COMPARISON_HOST.md`. Historical SSD-cache documentation was
left unchanged because it explicitly documents a removed implementation.
