# Legacy extraction

KMS extracted from MacXT, retaining keyboard, mouse, interrupt-mask and audio behavior, including existing limitations. DMA transfers use SoundOutputDMA; board memory and channel implementation remain in MacXT. Not a clean-room implementation. Original copyright retained in LICENSE.

The sound attenuator (commands $C4 and $C2) was written again in December 2026 from the pin traffic NeXTSTEP's volume keys produce: CLEANROOM_SPEC.md, "Sound attenuator: evidence".
