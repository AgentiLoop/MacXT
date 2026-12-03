/// Startup register subset for non-turbo monochrome boards.
/// Hardware layout reference: Previous src/bmap.c, src/sysReg.c and src/ioMemTabNEXT.c.
/// BMAP storage is modeled here; DMA, Ethernet transport and memory timing are not.
struct BoardRegisters {
    private let model: CPUModel
    private var bmap = [UInt8](repeating: 0, count: 64)

    init(model: CPUModel) {
        self.model = model
    }

    private var systemControl1: UInt32 {
        // Slot 0, DMA revision 1, 25 MHz CPU, 100 ns memory/video.
        // Experimental 68000/68020 selections use the 68030 board identity.
        model == .m68040 ? 0x0001_2052 : 0x0001_0152
    }

    func contains(_ address: UInt32) -> Bool {
        (0x0200_C000..<0x0200_C004).contains(address)
            || (0x0200_C800..<0x0200_C804).contains(address)
            || (model == .m68040 && ((0x020C_0000..<0x020C_0040).contains(address)
                || (0x820C_0000..<0x820C_0040).contains(address)))
    }

    func readByte(at address: UInt32) throws -> UInt8 {
        guard contains(address) else { throw MachineError.unmapped(address, write: false) }
        switch address {
        case 0x0200_C000..<0x0200_C004:
            let shift = (3 - (address - 0x0200_C000)) * 8
            return UInt8(truncatingIfNeeded: systemControl1 >> shift)
        case 0x0200_C800..<0x0200_C804:
            return 0 // motherboard occupies slot zero
        default:
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            // DATA_RW bit 29 reads high with no twisted-pair Ethernet connection.
            return bmap[offset] | (offset == 0x34 ? 0x20 : 0)
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        guard contains(address) else { throw MachineError.unmapped(address, write: true) }
        // Writes to identification registers do not change their readback values.
        if address >= 0x020C_0000 {
            bmap[Int((address & 0x7FFF_FFFF) - 0x020C_0000)] = value
        }
    }

    mutating func reset() {
        bmap = [UInt8](repeating: 0, count: 64)
    }
}
