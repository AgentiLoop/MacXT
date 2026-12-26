# Moved declaration

`ScreenSize` moved here from the NeXTdimension module (`Sources/NeXTdimension/ScreenSize.swift`, MacXT 5aa9527) so that the CPU boards and the Mac-side display can name a screen size without depending on the NeXTdimension board. The declaration was unchanged at that move; it has since gained MacXT's 1920 × 1088, 2048 × 1280 and 1680 × 1280 sizes. The `DimensionBoard` extension that shared its file stayed behind as `DimensionScreen.swift`. Where each size comes from is in CLEANROOM_SPEC.md. Original MIT copyright retained in LICENSE.
