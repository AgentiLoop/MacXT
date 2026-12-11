# Legacy extraction

Moved from MacXT's Optical.swift: the optical storage processor (OSP) registers at $02012000 with no drive connected and its two-buffer ECC engine. DMA is reached through the OpticalDMA protocol and the floppy-select control throws OpticalController.Unsupported.floppySelect instead of a board error, so the package depends only on OpticalECC. Only access control changed (public API for the board). Retains existing behavior and limitations; not a clean-room implementation. Original MIT copyright retained in LICENSE.
