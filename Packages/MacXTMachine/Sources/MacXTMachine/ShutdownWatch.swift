// Knowing that the guest is shutting down, from its system calls. From CLEANROOM_SPEC.md 3.8.6.
// Manual: MC68040UM section 3 (translation tables). The two calls are what NeXTSTEP's `halt`,
//   `reboot` and `shutdown` were measured to make ([compat]).

import M68K

// MARK: Shutdown watch

extension NeXTMachine {
    private func physicalLong(_ address: UInt32) -> UInt32? {
        let offset = Int(address &- NeXTBus.ramBase)
        if let at = bus.ramBanks.index(offset: offset, count: 4) {
            return bus.ram[at ..< at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        guard offset < bus.ramBanks.addressBytes - 3 else { return nil }
        var value: UInt32 = 0
        for lane in 0..<4 {
            guard let at = bus.ramBanks.index(offset: offset + lane) else { return nil }
            value = value << 8 | UInt32(bus.ram[at])
        }
        return value
    }

    /// Walks the 68040 user tables (root, pointer, page; 4 or 8 KiB pages) to read a long.
    private func virtualLong(_ address: UInt32, on core: MC68040) -> UInt32? {
        let tc = core.translationControlRegister
        if tc & 0x8000 == 0 { return physicalLong(address) }
        let bigPages = tc & 0x4000 != 0
        let offsetMask: UInt32 = bigPages ? 0x1FFF : 0x0FFF
        let tableMask: UInt32 = bigPages ? 0xFFFF_FF80 : 0xFFFF_FF00
        let pageIndex = bigPages ? address >> 13 & 0x1F : address >> 12 & 0x3F

        func valid(_ d: UInt32?) -> UInt32? { d.flatMap { $0 & 2 != 0 ? $0 : nil } }
        guard let root = valid(physicalLong((core.userRootPointer & 0xFFFF_FE00) + (address >> 25) * 4)),
              let table = valid(physicalLong((root & 0xFFFF_FE00) + (address >> 18 & 0x7F) * 4)),
              var leaf = physicalLong((table & tableMask) + pageIndex * 4) else { return nil }
        if leaf & 3 == 2 { leaf = physicalLong(leaf & ~3) ?? 0 }
        if leaf & 1 == 0 { return nil }
        return physicalLong(leaf & ~offsetMask | address & offsetMask)
    }

    /// Told where the processor is after every step and batch.
    func observeTrap(at pc: UInt32) {
        if instructions >= trapFourRefreshAt {
            trapFourRefreshAt = instructions + 4096
            trapFourTarget = physicalLong(cpu.m68040.vectorBaseRegister &+ 4 * 36)
        }
        let interesting = isShuttingDown ? liesInROM(pc) : pc == trapFourTarget
        guard interesting, cpu.m68040.statusRegister & supervisorBit != 0 else { return }
        if isShuttingDown {
            isShuttingDown = false
            return
        }
        let core = cpu.m68040
        switch core[data: 0] {
        case 55:
            isShuttingDown = true
        case 37:
            let words = [4, 8, 12].map { virtualLong(core.userStackPointer &+ UInt32($0), on: core) }
            isShuttingDown = (words[0], words[1]) == (1, 18) || (words[1], words[2]) == (1, 18)
        default:
            break
        }
    }
}
