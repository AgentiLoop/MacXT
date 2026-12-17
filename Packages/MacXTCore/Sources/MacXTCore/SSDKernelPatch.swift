// The machine's side of GuestPatches' SSDKernelPatch (MacXTPlus): main memory and the PV disk.

import Foundation
import GuestPatches

extension SSDKernelPatch {
    init(kernel: Data) throws { try self.init(kernel: kernel, ramBase: Int(NeXTBus.ramBase)) }

    mutating func installIfReady(pc: UInt32, supervisor: Bool, bus: inout NeXTBus) throws {
        try installIfReady(pc: pc, supervisor: supervisor, ram: &bus.ram, hasPV: bus.pvBlock != nil)
    }
}
