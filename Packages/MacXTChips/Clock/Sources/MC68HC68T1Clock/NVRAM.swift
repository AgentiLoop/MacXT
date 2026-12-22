// What NeXT's ROM keeps in the clock chip's 32 bytes of RAM (its "NVRAM"), and the bytes MacXT
// gives a machine that starts without kept ones.
// Manual: none; no data sheet describes NeXT's use of the RAM. Where each thing comes from:
//   - the fields and where they lie: NeXT's `struct nvram_info`, as the debugging symbols of
//     programs on the NeXTSTEP 3.3 disk give it (names, bit positions and widths);
//   - what the bits of byte 14 switch: the ROM's own `p` command, which names each;
//   - the values: what ROM Rev 2.5 v66 and Rev 3.3 v74 write to a blank chip;
//   - the checksum: the ROM takes these bytes and rewrites a chip whose sum differs.
//   The measurements are in this module's CLEANROOM_SPEC.md, Part 5.

/// The RAM by its fields. The guest writes bytes as it likes; MacXT's own changes go through
/// `edit`, which leaves a checksum the ROM takes.
struct ParameterRAM {
    static let count = 32

    /// The bits of byte 14 by the names the ROM's `p` command gives them.
    enum PowerOnTest {
        /// "perform power-on system test"
        static let systemTest: UInt8 = 0x01
        /// "verbose test mode": the ROM and the system show their start as text.
        static let verbose: UInt8 = 0x08
    }

    private enum Field {
        /// ni_reset, ni_allow_eject, ni_brightness and what lies between them.
        static let settings = 0..<3
        static let memoryCode = 10..<12
        static let powerOnTest = 14
        /// ni_bootcmd: up to 11 characters and a NUL. Its first two letters name the device.
        static let bootCommand = 18..<30
        static let bootDrive = 18..<20
        /// ni_cksum
        static let checksum = 30..<32
    }

    var bytes = [UInt8](repeating: 0, count: count)

    /// As the ROM leaves a blank chip on a board whose memory it writes down as `memoryCode`, but
    /// for three choices of MacXT's: the boot command is `sd` where the ROM's is `en`, memory is
    /// not tested at power-on, and the start is shown as text.
    static func started(memoryCode: UInt16) -> ParameterRAM {
        var ram = ParameterRAM()
        ram.edit { bytes in
            // ni_reset 9, ni_allow_eject, ni_brightness 61; volumes 0.
            bytes.replaceSubrange(Field.settings, with: [0x94, 0x0F, 0x40])
            bytes.replaceSubrange(Field.memoryCode, with: Self.bigEndian(memoryCode))
            bytes[Field.powerOnTest] = PowerOnTest.systemTest | PowerOnTest.verbose
            bytes.replaceSubrange(Field.bootDrive, with: "sd".utf8)
        }
        return ram
    }

    var isVerbose: Bool {
        get { bytes[Field.powerOnTest] & PowerOnTest.verbose != 0 }
        set {
            edit { bytes in
                bytes[Field.powerOnTest] &= ~PowerOnTest.verbose
                if newValue { bytes[Field.powerOnTest] |= PowerOnTest.verbose }
            }
        }
    }

    var bootDrive: String {
        get { String(decoding: bytes[Field.bootDrive], as: UTF8.self) }
        set {
            precondition(newValue.utf8.count == Field.bootDrive.count, "a boot drive is two letters")
            edit { $0.replaceSubrange(Field.bootDrive, with: newValue.utf8) }
        }
    }

    var bootCommand: String {
        get { String(decoding: bytes[Field.bootCommand].prefix { $0 != 0 }, as: UTF8.self) }
        set {
            let blank = Field.bootCommand.count - newValue.utf8.count
            guard blank >= 1 else { return }
            edit { $0.replaceSubrange(Field.bootCommand, with: newValue.utf8 + [UInt8](repeating: 0, count: blank)) }
        }
    }

    private mutating func edit(_ change: (inout [UInt8]) -> Void) {
        change(&bytes)
        bytes.replaceSubrange(Field.checksum, with: Self.bigEndian(checksum))
    }

    /// The fifteen 16-bit words before it added with end-around carry, complemented: the Rev 2.5
    /// v66 ROM's routine $0100643C, called at $010075FA and $0100764A (as MacXT2 cites them).
    private var checksum: UInt16 {
        let sum = stride(from: 0, to: Field.checksum.lowerBound, by: 2).reduce(0) { $0 + Int(bytes[$1]) << 8 + Int(bytes[$1 + 1]) }
        // The carries of fifteen words, and the one that adding those can make.
        let folded = sum & 0xFFFF + sum >> 16
        return ~UInt16(folded & 0xFFFF + folded >> 16)
    }

    private static func bigEndian(_ word: UInt16) -> [UInt8] { [UInt8(word >> 8), UInt8(word & 0xFF)] }
}

extension RTCSerial {
    /// A chip as the ROM leaves a blank one on a board with this memory, but for MacXT's choices.
    public init(memoryCode: UInt16) {
        self.init()
        ram = .started(memoryCode: memoryCode)
    }

    /// "verbose test mode": text (true) or pictures (false) while the machine starts.
    public var verboseBoot: Bool {
        get { ram.isVerbose }
        set { ram.isVerbose = newValue }
    }

    /// The device of the ROM's boot command, its first two letters: "sd", "fd", "en".
    public var bootDrive: String {
        get { ram.bootDrive }
        set { ram.bootDrive = newValue }
    }

    /// The ROM's whole boot command, as its `p` command stores it ("sd", "fd", "sd -s"): up to 11
    /// characters. Longer text is not stored.
    public var bootCommand: String {
        get { ram.bootCommand }
        set { ram.bootCommand = newValue }
    }
}
