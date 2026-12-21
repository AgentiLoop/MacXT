// What NeXT's ROM keeps in the clock chip's 32 bytes of RAM (its "NVRAM"), and the bytes MacXT
// gives a machine that starts without kept ones.
// Manual: none; no data sheet describes NeXT's use of the RAM. Where each thing comes from:
//   - the fields and where they lie: NeXT's `struct nvram_info`, as the debugging symbols of
//     programs on the NeXTSTEP 3.3 disk give it (names, bit positions and widths);
//   - what the bits of byte 14 switch: the ROM's own `p` command, which names each;
//   - the values: what ROM Rev 2.5 v66 and Rev 3.3 v74 write to a blank chip;
//   - the checksum: the ROM takes these bytes and rewrites a chip whose sum differs.
//   The measurements are in this module's CLEANROOM_SPEC.md, Part 5.

extension RTCSerial {
    /// The bits of RAM byte 14 by the names the ROM's `p` command gives them.
    enum PowerOnTest {
        /// "perform power-on system test"
        static let systemTest: UInt8 = 0x01
        /// "verbose test mode": the ROM and the system show their start as text.
        static let verbose: UInt8 = 0x08
    }

    /// A chip as the ROM leaves a blank one on a board whose memory it writes down as
    /// `memoryCode`, but for three choices of MacXT's: the boot command is `sd` where the
    /// ROM's is `en`, memory is not tested at power-on, and the start is shown as text.
    public init(memoryCode: UInt16) {
        self.init()
        // ni_reset 9, ni_allow_eject, ni_brightness 61; volumes 0.
        ram[0] = 0x94; ram[1] = 0x0F; ram[2] = 0x40
        ram[10] = UInt8(memoryCode >> 8); ram[11] = UInt8(memoryCode & 0xFF)
        ram[14] = PowerOnTest.systemTest | PowerOnTest.verbose
        ram.replaceSubrange(18..<20, with: Array("sd".utf8))
        updateChecksum()
    }

    /// "verbose test mode": text (true) or pictures (false) while the machine starts.
    public var verboseBoot: Bool {
        get { ram[14] & PowerOnTest.verbose != 0 }
        set {
            ram[14] = newValue ? ram[14] | PowerOnTest.verbose : ram[14] & ~PowerOnTest.verbose
            updateChecksum()
        }
    }

    /// The device of the ROM's boot command, its first two letters: "sd", "fd", "en".
    public var bootDrive: String {
        get { String(decoding: ram[18..<20], as: UTF8.self) }
        set {
            let letters = Array(newValue.utf8)
            precondition(letters.count == 2, "a boot drive is two letters")
            ram.replaceSubrange(18..<20, with: letters)
            updateChecksum()
        }
    }

    /// The ROM's whole boot command, RAM bytes 18-29 (ni_bootcmd): up to 11 characters and a
    /// NUL, as the ROM's `p` command stores it ("sd", "fd", "sd -s"). Longer text is not stored.
    public var bootCommand: String {
        get { String(decoding: ram[18..<30].prefix { $0 != 0 }, as: UTF8.self) }
        set {
            let letters = Array(newValue.utf8)
            guard letters.count <= 11 else { return }
            ram.replaceSubrange(18..<30, with: letters + [UInt8](repeating: 0, count: 12 - letters.count))
            updateChecksum()
        }
    }

    /// Bytes 30 and 31 (ni_cksum): the fifteen 16-bit words before them added with end-around
    /// carry, complemented. Adapted from MacXT2's ParameterMemory.checksum(of:), which cites
    /// Rev 2.5 v66 ROM routine $0100643C and callers $010075FA/$0100764A.
    private mutating func updateChecksum() {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: 30, by: 2) {
            sum += UInt32(ram[index]) << 8 | UInt32(ram[index + 1])
            if sum >= 0x1_0000 { sum = sum - 0x1_0000 + 1 }
        }
        let checksum = ~UInt16(truncatingIfNeeded: sum)
        ram[30] = UInt8(checksum >> 8); ram[31] = UInt8(checksum & 255)
    }
}
