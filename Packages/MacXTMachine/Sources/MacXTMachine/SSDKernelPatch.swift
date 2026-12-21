// The machine's side of GuestPatches' SSDKernelPatch (MacXTPlus): main memory and the PV disk.
// From CLEANROOM_SPEC.md 3.13, item 4.
// Manual: none. The patch changes NeXT's kernel in memory ([compat]); the device it turns the
//   kernel to is MacXT's own (Packages/MacXTPlus/PVBlock/CLEANROOM_SPEC.md).

import Foundation
import GuestPatches

extension SSDKernelPatch {
    init(kernel: Data) throws { try self.init(kernel: kernel, ramBase: Int(NeXTBus.ramBase)) }

    mutating func installIfReady(pc: UInt32, supervisor: Bool, bus: inout NeXTBus) throws {
        guard !installed else { return }
        let banks = bus.ramBanks
        let hasPV = bus.pvBlock != nil
        let mapping: ((Int) -> Int?)? = banks.isFull ? nil : { banks.index(offset: $0) }
        _ = try bus.patchRAM { ram in
            try installIfReady(pc: pc, supervisor: supervisor, ram: &ram, hasPV: hasPV, ramIndex: mapping)
            return installed
        }
    }
}
