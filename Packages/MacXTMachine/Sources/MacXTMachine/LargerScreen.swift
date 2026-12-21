// Larger-screen support: NeXTBus's entry points into GuestPatches' HDScreen (MacXTPlus),
// from CLEANROOM_SPEC.md 3.9 and 3.13.
// Manual: none. A screen larger than NeXT's own is MacXT's, made by changing the boot ROM's
//   display description and NeXT's kernel in memory ([compat]).

import Foundation
import GuestPatches
import GuestScreen
import NeXTdimension

extension NeXTBus {
    static func videoMemoryBytes(_ screen: ScreenSize, color: Bool, turbo: Bool) -> Int {
        HDScreen.videoMemoryBytes(width: screen.width, height: screen.height, color: color, turbo: turbo)
    }

    static func describingScreen(_ screen: ScreenSize, rom image: [UInt8], turbo: Bool, color: Bool = false) throws -> [UInt8] {
        do {
            return try HDScreen.describing(width: screen.width, height: screen.height, rom: image, turbo: turbo, color: color)
        } catch is HDScreen.Unsupported {
            throw MachineError.screenUnsupported
        }
    }

    static func movingEarlyGlobals(in image: [UInt8], to videoBytes: Int) -> [UInt8] {
        HDScreen.movingEarlyGlobals(in: image, to: videoBytes)
    }

    /// Answers whether the kernel's memory was changed.
    @discardableResult
    mutating func extendKernelVideoMemory() -> Bool {
        guard ramBanks.megabytes[0] != 0 else { return false }
        let window = min(ramBytes.count, 0x20_0000)
        let populated = min(window, ramBanks.megabytes[0] << 20)
        let pages = populated >> RAMPages.shift
        let counts = (0..<pages).map { ramPages[$0] }
        var ranges = [0..<populated]
        if let seen = kernelScanned, seen.epoch == ramEpoch {
            ranges = []
            for page in 0..<pages where seen.counts[page] != counts[page] {
                let span = page << RAMPages.shift..<(page + 1) << RAMPages.shift
                if let last = ranges.last, last.upperBound == span.lowerBound { ranges[ranges.count - 1] = last.lowerBound..<span.upperBound }
                else { ranges.append(span) }
            }
            if ranges.isEmpty { return false }
        }
        let (width, height, color, turbo, videoBytes) = (screen.width, screen.height, color, turbo, video.count)
        let changed: Bool
        if populated == window {
            changed = patchRAM {
                HDScreen.extendKernel(ram: &$0, width: width, height: height, color: color, turbo: turbo,
                                      videoBytes: videoBytes, ranges: ranges)
            }
        } else {
            // The 1 MiB first bank repeats in the kernel's 2 MiB search window.
            // Scan both aliases so signatures crossing the mirror remain contiguous.
            var visible = Array(ramBytes.prefix(populated))
            visible += visible
            let original = visible
            ranges += ranges.map { $0.lowerBound + populated..<$0.upperBound + populated }
            let patched = HDScreen.extendKernel(ram: &visible, width: width, height: height, color: color, turbo: turbo,
                                               videoBytes: videoBytes, ranges: ranges)
            changed = patchRAM { ram in
                guard patched else { return false }
                for offset in visible.indices where visible[offset] != original[offset] {
                    ram[offset % populated] = visible[offset]
                }
                return true
            }
        }
        kernelScanned = (ramEpoch, counts)
        return changed
    }
}
