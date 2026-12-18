// Larger-screen support: NeXTBus's entry points into GuestPatches' HDScreen (MacXTPlus).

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

    mutating func extendKernelVideoMemory() {
        HDScreen.extendKernel(ram: &ram, width: screen.width, height: screen.height,
                              color: color, turbo: turbo, videoBytes: video.count)
    }
}
