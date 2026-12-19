# Legacy extraction

Moved from MacXT's DMA.swift: the Fujitsu MB610313 DMA controller's channel registers and transfers (SCSI, sound, DSP, SCC, Ethernet, video), with the SCSI/floppy burst staging from SCSIDMA.swift. Main memory's base address, $04000000, is a package constant instead of NeXTBus.ramBase, so the package depends only on the device packages whose DMA protocols it serves. Only access control changed (public API for the board). Retains existing behavior and limitations; not a clean-room implementation. Original MIT copyright retained in LICENSE.

The Ethernet receive transfer and the video retrace rule were reduced in December 2026 to what NeXT's drivers were measured to need: CLEANROOM_SPEC.md, "Ethernet receive: evidence" and `videoRetrace`.
