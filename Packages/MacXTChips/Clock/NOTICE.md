# Legacy extraction, with the RAM's contents re-derived

`RTCSerial.swift` (the chip) was copied from MacXT, local baseline commit 2543253. It retains existing compatibility behavior and limitations and is not a clean-room implementation. Access control, imports and explicit dependency boundaries are adapted.

`NVRAM.swift` (what NeXT's ROM keeps in the chip's RAM, and the bytes a machine starts with) was written again in December 2026 from NeXT's `struct nvram_info` as the debugging symbols on the NeXTSTEP 3.3 disk give it, from what the ROM's `p` command says of each test bit, and from what ROM Rev 2.5 v66 and Rev 3.3 v74 were measured to write to a blank chip; CLEANROOM_SPEC.md, Part 5, has the measurements. The image it replaces was in `RTCSerial.swift`; this one was written by someone who had read that and a review of how it resembled the Previous emulator's defaults, so it is not clean-room either. Original MIT copyright retained in LICENSE.
