# Display upload layout validation — cycle 42

`PictureLayout` (since December 2026 in `Sources/EmulatorDisplay/PictureMemory.swift`) validates uploads using
the available byte budget instead of multiplying untrusted dimensions and strides
before checking the result. The RGBA convenience overload bounds its width before
computing a row. The formatted overload checks positive dimensions/stride and
UInt32 shader representability, rounds texel counts with quotient/remainder,
bounds row storage before multiplication, then compares preceding rows against
`(byteCount - row) / rowBytes`. The final-gap decision also uses division.

This changes the validation strategy, not the public API, shader, texture formats
or row-upload policy. No additional layout type or allocation is introduced.
The offset multiplication for the final row is reached only after that row has
been proved to fit. A single row with an Int.max stride remains valid because
there need not be any bytes after its last pixel.

## Regression evidence

`Tests/EmulatorDisplayTests/UploadLayoutTests.swift:5–28` exercises Int.min/Int.max,
zero dimensions and strides, overflowing multi-row descriptions, the convenience
overload, unchanged prior pixels after rejection and a valid enormous stride.
With the original implementation the focused Debug test built but the test helper
terminated with signal 5. After the change both new tests passed. The original
log does not include a stack trace; it establishes process termination, not an
independently symbolicated crash location.

Lines 30–76 compare every rendered BGRA byte for RGBA, RGBX, RGB444 and gray2 at
widths 1/3/4/5, heights 1/3, gaps 0/1/7, and present/absent final gaps. Each case also
checks that an input one byte short of its required last pixel leaves the prior
picture unchanged. Tests use the local Metal device and offscreen rendering.

## Validation and limits

Host Debug and Release passed all four reported runs (1, 25, 11 and 18 tests).
The root Release suite passed all 397 reported tests; Release MacXT built.
Both changed Swift files passed analysis. Logs: `/tmp/macxt-c42-*.log`.
Implementation and tests: `9657f68`.

This is a robustness improvement, not a measured performance improvement. There
was no throughput, CPU/power, process-memory or real-guest experiment. Constructor,
offscreen-target sizing and direct calls to PictureFormat.rowBytes retain their
existing valid-input expectations; this change concerns the two upload entry
points only. Resource allocation failure and dimensions exceeding Metal device
limits with sufficiently large backing arrays were not exercised.

DiskImageTools and DisplayWatchdog were inspected and left unchanged; no useful
redesign of those files was established in this step.
