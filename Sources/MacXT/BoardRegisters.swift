/// Startup register subset for non-turbo monochrome boards.
/// Hardware layout reference: Previous src/bmap.c, src/sysReg.c and src/ioMemTabNEXT.c.
/// BMAP storage is modeled here; DMA, Ethernet transport and memory timing are not.
struct BoardRegisters {
    private let model: CPUModel
    private var bmap = [UInt8](repeating: 0, count: 64)
    // Previous ioMemTabNEXT.c exposes five byte latches; no cycle timing is modeled.
    // Zero on reset is a deterministic emulator default, not a verified hardware value.
    private var memoryTiming = [UInt8](repeating: 0, count: 5)
    // Previous ioMemTabNEXT.c: four-byte brightness storage, no display side effects.
    // Zero on reset is an emulator default; physical brightness semantics are unverified.
    private var brightness = [UInt8](repeating: 0, count: 4)
    // Disconnected optical drives: track, sector/increment, encoded count and mask.
    // Previous mo.c 243–314, 1498–1524, 1638–1642. No formatter events or commands.
    // Zero initialization/board reset is an emulator default, not a hardware claim.
    private var opticalAddress = [UInt8](repeating: 0, count: 4)
    private var opticalMask: UInt8 = 0
    // Offsets $06–$16 of the optical block: formatter CSR2/CSR1, drive command/status
    // high and low, error status, ECC count, init, format, mark, $0F and flags 0–6
    // (Previous mo.c 334–470 and 529–600, ioMemTabNEXT.c 230–246). With no drive
    // connected, drive commands are ignored, Read Status returns 0 and the formatter's
    // disk modes never run; error status and ECC count stay 0. ECC buffer transfers
    // (CSR1 bits $80/$40) would need optical DMA and halt as unimplemented.
    private var opticalControl = [UInt8](repeating: 0, count: 0x11)
    private var systemControl2 = [UInt8](repeating: 0, count: 4)
    // All current diagnostic profiles use the old RTC; newer RTC chips are absent.
    private var rtc = RTCSerial()
    private var kms = KMS()
    private var scc = SCC()
    private var dma = DMAController()
    private var esp: ESP
    private var ethernet = Ethernet()
    // BMAP data register ($020C0034) bits 31 and 28 both set select the twisted-pair
    // transceiver, both clear thin wire (Previous bmap.c 120–130). No twisted-pair
    // network is attached, so that selection disconnects Ethernet loopback.
    private var twistedPairSelected = false
    // Floppy control/status at $02014108 and the Intel 82077 at $02014100–$02014107,
    // decode mask $1E12F (Previous src/floppy.c 880–903, 1213–1355, ioMemTabNEXT.c
    // 272–282, itomato 3c34677). No floppy drive is connected. Bit $40 of a control
    // write selects the 82077 instead of SCSI for DMA on non-68030 boards; no DMA
    // transfer runs, so the selection is not stored.
    private var interruptStatus: UInt32 = 0
    private var interruptMask: UInt32 = 0

    enum UnsupportedControl: Error, CustomStringConvertible {
        case dspStart, remoteInterrupt, dspMemory, opticalFloppySelect, opticalECCTransfer

        var description: String {
            if case .opticalFloppySelect = self { return "Unimplemented optical control: floppy select" }
            if case .opticalECCTransfer = self { return "Unimplemented optical control: ECC buffer transfer" }
            return "Unimplemented SCR2 control: \(selfName)"
        }
        private var selfName: String {
            switch self {
            case .dspStart: "DSP start"
            case .remoteInterrupt: "remote interrupt"
            case .dspMemory: "DSP memory enable"
            case .opticalFloppySelect: "optical/floppy select"
            case .opticalECCTransfer: "optical ECC transfer"
            }
        }
    }

    // Previous sysReg.c/sysReg.h; NetBSD next68k/include/cpu.h interrupt layout.
    var interruptLevel: Int {
        let pending = interruptStatus & interruptMask
        if pending & 0xC000_0000 != 0 { return 7 }
        if pending & 0x2000_0000 != 0 && systemControl2[2] & 0x80 != 0 { return 7 }
        if pending & 0x3FFC_0000 != 0 { return 6 }
        if pending & 0x0003_8000 != 0 { return 5 }
        if pending & 0x0000_4000 != 0 { return 4 }
        if pending & 0x0000_3FFC != 0 { return 3 }
        if pending & 2 != 0 { return 2 }
        return pending & 1 != 0 ? 1 : 0
    }

    init(model: CPUModel) {
        self.model = model
        esp = ESP(is53C90A: model == .m68040)
    }

    private var systemControl1: UInt32 {
        // Slot 0, DMA revision 1, 25 MHz CPU, 100 ns memory/video.
        // Experimental 68000/68020 selections use the 68030 board identity.
        model == .m68040 ? 0x0001_2052 : 0x0001_0152
    }

    func contains(_ address: UInt32) -> Bool {
        (0x0200_C000..<0x0200_C004).contains(address)
            || (0x0200_C800..<0x0200_C804).contains(address)
            || (0x0200_D000..<0x0200_D004).contains(address)
            || (0x0200_7000..<0x0200_7004).contains(address)
            || (0x0200_7800..<0x0200_7804).contains(address)
            || (0x0200_6010..<0x0200_6015).contains(address)
            || (0x0201_0000..<0x0201_0004).contains(address)
            || Self.opticalRegister(address) != nil
            || (0x0200_E000..<0x0200_F000).contains(address)
            || SCC.contains(address)
            || Self.floppyRegister(address) != nil
            || ESP.register(address) != nil
            || Ethernet.register(address) != nil
            || (model == .m68040 && ((0x020C_0000..<0x020C_0040).contains(address)
                || (0x820C_0000..<0x820C_0040).contains(address)))
    }

    /// Offset 0–8 within the floppy block for addresses that decode to it.
    private static func floppyRegister(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000..<0x0201_6000).contains(address) else { return nil }
        let decoded = (address - 0x0200_0000) & 0x1_E12F
        return (0x1_4100...0x1_4108).contains(decoded) ? decoded - 0x1_4100 : nil
    }

    /// The canonical $02012000–$02012016 address for the optical block, whose decode
    /// mask $1E01F repeats it every $20 bytes through $02013FFF.
    private static func opticalRegister(_ address: UInt32) -> UInt32? {
        guard (0x0201_2000..<0x0201_4000).contains(address), address & 0x1F <= 0x16 else { return nil }
        return 0x0201_2000 | (address & 0x1F)
    }

    /// The 68030 board is Previous's NEXT_CUBE030; the others are 68040 cubes.
    private var isCube030: Bool { model != .m68040 }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        guard contains(address) else { throw MachineError.unmapped(address, write: false) }
        if let register = Self.floppyRegister(address) {
            // floppy_stat_read: no media ID; the drive-ID bit reports "no drive" except
            // on the 68030 Computer, where the absent 82077 bus-errors instead.
            if register == 8 { return isCube030 ? 0 : 0x04 }
            if isCube030 { throw NeXTBusError(address: address, write: false) }
            throw MachineError.unmapped(address, write: false) // 82077 not modeled
        }
        if ESP.register(address) != nil {
            return try esp.readByte(at: address, interrupts: &interruptStatus)
        }
        if Ethernet.register(address) != nil { return ethernet.readByte(at: address) }
        let canonical = Self.opticalRegister(address) ?? address
        switch canonical {
        case 0x0201_2006...0x0201_2016:
            let register = Int(canonical & 0x1F)
            return register == 0x0A || register == 0x0B ? 0 : opticalControl[register - 6]
        case 0x0200_E000..<0x0200_F000:
            return kms.readByte(at: address, interrupts: &interruptStatus)
        case 0x0201_8000..<0x0201_A000:
            return scc.readByte(at: address, interrupts: &interruptStatus)
        case 0x0201_2000..<0x0201_2004:
            let lane = Int(canonical - 0x0201_2000)
            // Increment is write-only. Count zero encodes 256 sectors; no transfer runs.
            return opticalAddress[lane] & (lane == 2 ? 0x0F : 0xFF)
        case 0x0201_2004:
            return 0 // No connected drive completion/attention and no formatter events.
        case 0x0201_2005:
            return opticalMask
        case 0x0201_0000..<0x0201_0004:
            return brightness[Int(address - 0x0201_0000)]
        case 0x0200_6010..<0x0200_6015:
            return memoryTiming[Int(address - 0x0200_6010)]
        case 0x0200_7000..<0x0200_7004:
            return UInt8(truncatingIfNeeded: interruptStatus >> ((3 - (address - 0x0200_7000)) * 8))
        case 0x0200_7800..<0x0200_7804:
            return UInt8(truncatingIfNeeded: interruptMask >> ((3 - (address - 0x0200_7800)) * 8))
        case 0x0200_D000..<0x0200_D004:
            return systemControl2[Int(address - 0x0200_D000)]
        case 0x0200_C000..<0x0200_C004:
            let shift = (3 - (address - 0x0200_C000)) * 8
            return UInt8(truncatingIfNeeded: systemControl1 >> shift)
        case 0x0200_C800..<0x0200_C804:
            return 0 // motherboard occupies slot zero
        default:
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            // DATA_RW: heartbeat (bit 29) high and ILBC (bit 28) low with no twisted-pair
            // Ethernet connection (bmap.c bmap_get).
            return offset == 0x34 ? (bmap[offset] & ~0x30) | 0x20 : bmap[offset]
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        guard contains(address) else { throw MachineError.unmapped(address, write: true) }
        if let register = Self.floppyRegister(address) {
            if register == 8 {
                // Reset and eject (bits $20/$80) have nothing to act on without a drive.
                return
            }
            if isCube030 { throw NeXTBusError(address: address, write: true) }
            throw MachineError.unmapped(address, write: true)
        }
        if ESP.register(address) != nil {
            try esp.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        }
        if Ethernet.register(address) != nil {
            ethernet.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        }
        let canonical = Self.opticalRegister(address) ?? address
        switch canonical {
        case 0x0201_2006...0x0201_2016:
            let register = Int(canonical & 0x1F)
            if register == 7 {
                if value & 0xC0 != 0 { throw UnsupportedControl.opticalECCTransfer }
                if value & 0x20 != 0 { opticalControl[2] = 0; opticalControl[3] = 0 } // Read Status
            }
            opticalControl[register - 6] = value
            return
        case 0x0200_E000..<0x0200_F000:
            try kms.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        case 0x0201_8000..<0x0201_A000:
            try scc.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        case 0x0201_2000..<0x0201_2004:
            opticalAddress[Int(canonical - 0x0201_2000)] = value
            return
        case 0x0201_2004:
            if value & 2 != 0 { throw UnsupportedControl.opticalFloppySelect }
            // Bits 2–7 clear pending OSP events (none in this subset); bit 0 resets
            // connected drives only. Neither operation clears address/mask registers.
            interruptStatus &= ~0x0000_2000
            return
        case 0x0201_2005:
            opticalMask = value
            interruptStatus &= ~0x0000_2000 // No pending optical source can assert it.
            return
        case 0x0201_0000..<0x0201_0004:
            brightness[Int(address - 0x0201_0000)] = value
            return
        case 0x0200_6010..<0x0200_6015:
            memoryTiming[Int(address - 0x0200_6010)] = value
            return
        case 0x0200_7000..<0x0200_7004:
            let shift = (3 - (address - 0x0200_7000)) * 8
            interruptStatus = (interruptStatus & ~(0xFF << shift)) | UInt32(value) << shift
            return
        case 0x0200_7800..<0x0200_7804:
            let shift = (3 - (address - 0x0200_7800)) * 8
            interruptMask = (interruptMask & ~(0xFF << shift)) | UInt32(value) << shift
            return
        case 0x0200_D000..<0x0200_D004:
            let lane = Int(address - 0x0200_D000)
            // Unsupported device activation must not latch configuration.
            if lane == 0 {
                if value & 0x80 != 0 { throw UnsupportedControl.dspStart }
                if value & 0x04 != 0 { throw UnsupportedControl.remoteInterrupt }
                let changed = UInt32((systemControl2[0] ^ value) & 3)
                interruptStatus = (interruptStatus & ~changed) | (UInt32(value) & changed)
            }
            if lane == 2 {
                var readback = value
                if value & 1 == 0 {
                    rtc.resetInterface()
                } else if systemControl2[2] & 2 != 0 && value & 2 == 0 {
                    let bit = try rtc.exchange(value & 4 != 0)
                    readback = (value & ~4) | (bit ? 4 : 0)
                }
                systemControl2[2] = readback
                return
            }
            if lane == 3 {
                // Bit $80 (SCR2_ROM): Previous src/sysReg.c 460–473 (itomato mirror
                // 3c34677) only latches the inverted non-Turbo "local only" state;
                // its memory.c 1075–1081 ROM mapping never changes. Latched here too.
                if value & 0x20 != 0 { throw UnsupportedControl.dspMemory }
            }
            systemControl2[lane] = value
            return
        default: break
        }
        // Writes to identification registers do not change their readback values.
        if address >= 0x020C_0000 {
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            if offset == 0x34 && (value ^ bmap[offset]) & 0x90 != 0 {
                if value & 0x90 == 0x90 { twistedPairSelected = true }
                if value & 0x90 == 0 { twistedPairSelected = false }
            }
            bmap[offset] = value
        }
    }

    /// Aligned long write to the KMS data register ($0200E004, aliased every 16 bytes).
    mutating func writeKMSData(_ value: UInt32) throws {
        try kms.writeData(value, interrupts: &interruptStatus)
    }

    /// 32-bit DMA controller register access; `address` is a device-bank address.
    func readDMALong(at address: UInt32) -> UInt32? {
        DMAController.register(at: address).map { dma.readLong(channel: $0.channel, register: $0.register) }
    }

    mutating func writeDMALong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard let target = DMAController.register(at: address) else { return false }
        try dma.writeLong(value, channel: target.channel, register: target.register, interrupts: &interruptStatus)
        return true
    }

    /// One Ethernet I/O pass; microseconds until the next, or nil while held in reset.
    mutating func ethernetIO(ram: inout [UInt8]) throws -> Int? {
        // enet_state: loopback unless TXMODE_DIS_LOOP is set or, on BMAP boards, the
        // twisted-pair transceiver is selected; no external network exists.
        let loopback = !(model == .m68040 && twistedPairSelected)
        return try ethernet.io(loopback: loopback, dma: &dma, ram: &ram, interrupts: &interruptStatus)
    }

    mutating func reset() {
        bmap = [UInt8](repeating: 0, count: 64)
        memoryTiming = [UInt8](repeating: 0, count: 5)
        brightness = [UInt8](repeating: 0, count: 4)
        opticalAddress = [UInt8](repeating: 0, count: 4)
        opticalMask = 0
        opticalControl = [UInt8](repeating: 0, count: 0x11)
        systemControl2 = [UInt8](repeating: 0, count: 4)
        rtc.resetInterface() // Battery-backed RAM survives a board reset.
        kms.reset()
        dma.reset()
        interruptStatus = 0
        scc.reset(interrupts: &interruptStatus)
        esp.reset(interrupts: &interruptStatus)
        ethernet.reset(interrupts: &interruptStatus)
        twistedPairSelected = false
        interruptMask = 0
    }
}
