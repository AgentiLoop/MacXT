/// Turbo memory controller registers at $02200000–$0220FFFF: the turbo boards' own
/// system control register 1, a control register, the NMI register and the video
/// interrupt and timing registers. No NeXT manual for the turbo memory controller is held
/// by this project, so the registers modelled are those the ROM and NeXTSTEP read back,
/// each pinned by a test and by the headless boots. The ADB registers at $02208000
/// are not modeled and are not decoded here.
public struct TMC {
    public static let videoInterrupt: UInt32 = 0x0000_2000
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    /// 33 MHz CPU, a memory speed of 100 ns, CPU type 8 (cube),
    /// 4 (monochrome station) or 5 (color station), slot bits set on a station and
    /// every unused bit 1.
    public let systemControl1: UInt32
    private var control: UInt32 = 0x0D17_038F
    private var nmi: UInt8 = 0
    private var videoControl: UInt8 = 0
    // Front porch, sync, back porch and display count of each axis.
    private var horizontal: UInt32 = 0x18 << 25 | 0x20 << 19 | 0x48 << 12 | 0x118
    private var vertical: UInt32 = 0x08 << 25 | 0x08 << 19 | 0x30 << 12 | 0x340
    /// The size of the display. NeXTSTEP 3.3 takes a turbo board's screen size from the
    /// display counts, the low 12 bits of the two timing registers: the width in units of
    /// four pixels and the height (kernel mk-171.9, $04097EF6 for color and $040975F0 for
    /// monochrome, read from a memory dump). Another size than the boards' own is always
    /// read back there, whatever timing the guest writes. Nil keeps the boards' own
    /// 1120 by 832 timing.
    public var displaySize: (width: Int, height: Int)?

    public init(station: Bool, color: Bool) {
        systemControl1 = 0x0FFF_0F08 | 0xD7 | (station ? 0xF000_0000 | (color ? 0x5000 : 0x4000) : 0x8000)
    }

    /// The register offset for addresses in the controller's bank, ADB excluded.
    public static func register(_ address: UInt32) -> UInt32? {
        guard address >> 16 == 0x0220, address & 0xFF00 != 0x8000 else { return nil }
        return address & 0xFFFF
    }

    private func byte(_ value: UInt32, _ offset: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: value >> ((3 - offset & 3) * 8))
    }

    private func merged(_ old: UInt32, _ value: UInt8, _ offset: UInt32) -> UInt32 {
        let shift = (3 - offset & 3) * 8
        return old & ~(0xFF << shift) | UInt32(value) << shift
    }

    /// Registers not modelled read zero, as do offsets beyond them.
    public func readByte(_ offset: UInt32) -> UInt8 {
        switch offset {
        case 0..<4: return byte(systemControl1, offset)
        case 16..<20: return byte(control, offset)
        case 35: return nmi
        case 128: return videoControl
        case 136..<140:
            return byte(displaySize.map { horizontal & ~0xFFF | UInt32($0.width / 4) } ?? horizontal, offset)
        case 140..<144:
            return byte(displaySize.map { vertical & ~0xFFF | UInt32($0.height) } ?? vertical, offset)
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32) {
        switch offset {
        case 18: control = merged(control, value & ~0x04, offset) // no parity memory
        case 16..<20: control = merged(control, value, offset)
        case 35:
            nmi = value & 1
            interrupts = nmi != 0 ? interrupts | Self.nmiInterrupt : interrupts & ~Self.nmiInterrupt
        case 128:
            // Bit 0 is the pending retrace interrupt, cleared by writing it; bit 1
            // enables that interrupt and bit 2 the display.
            videoControl = value & ~1
            if value & 1 != 0 { interrupts &= ~Self.videoInterrupt }
        case 136..<140: horizontal = merged(horizontal, value, offset)
        case 140..<144: vertical = merged(vertical, value, offset)
        default: break
        }
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard videoControl & 2 != 0 else { return }
        videoControl |= 1
        interrupts |= Self.videoInterrupt
    }

    /// Resets the controller.
    public mutating func reset() {
        let displaySize = displaySize
        self = TMC(systemControl1: systemControl1)
        self.displaySize = displaySize
    }

    private init(systemControl1: UInt32) { self.systemControl1 = systemControl1 }
}
