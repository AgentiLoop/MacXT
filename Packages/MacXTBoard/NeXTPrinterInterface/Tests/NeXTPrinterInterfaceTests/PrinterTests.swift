import Testing
import NeXTPrinterInterface

// The interface driven as NeXT's printer driver drives it, with no printer connected
// (CLEANROOM_SPEC.md, Part 4).

private struct Rig {
    var printer = Printer()
    mutating func or(_ register: UInt32, _ bits: UInt8) throws { try printer.writeByte(printer.readByte(register) | bits, register: register) }
    mutating func and(_ register: UInt32, _ bits: UInt8) throws { try printer.writeByte(printer.readByte(register) & bits, register: register) }
    var firstLong: UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(printer.readByte($1)) } }
    /// lpr_send: waits while bits 5 and 4 of byte 2 are both set, then the command byte and
    /// the data long.
    mutating func send(_ command: UInt8, _ data: UInt32) throws {
        #expect(printer.readByte(2) & 0x30 != 0x30)
        try printer.writeByte(command, register: 3)
        printer.writeData(data)
    }
    /// np_recv: waits while bit 3 of byte 2 is set; a word has come if bit 2 or bit 1 of
    /// byte 1 is set, with its command in byte 3 and its data in the long at 4.
    mutating func receive() -> (command: UInt8, data: UInt32)? {
        #expect(firstLong & 0x0800 == 0)
        guard firstLong & 0x0006_0000 != 0 else { return nil }
        return (printer.readByte(3), (4..<8).reduce(0) { $0 << 8 | UInt32(printer.readByte($1)) })
    }
}

@Test func eightRegisters() {
    #expect(Printer.register(0x0200_F000) == 0)
    #expect(Printer.register(0x0200_F007) == 7)
    for address: UInt32 in [0x0200_EFFF, 0x0200_F008, 0x0200_F010, 0x0200_FFF4] {
        #expect(Printer.register(address) == nil)
    }
}

// np_power_on: the line off and on (byte 2, bit 1), the power on (byte 1, bit 7), the
// command $FF with $FFFFFFFF, whatever comes back thrown away; then command 4 and up to
// forty looks for an answer with command $C4. With none it switches the power and the
// line off again and gives up.
@Test func theDriverFindsNoPrinter() throws {
    var rig = Rig()
    try rig.and(2, ~0x02)                       // np_attach
    #expect(rig.firstLong == 0)
    try rig.and(2, ~0x02)
    try rig.or(2, 0x02)
    try rig.or(1, 0x80)
    #expect(rig.firstLong == 0x0080_0200)
    try rig.send(0xFF, 0xFFFF_FFFF)
    #expect(rig.receive() == nil)
    try rig.send(0x04, 0)
    for _ in 0..<40 { #expect(rig.receive() == nil) }
    try rig.and(1, 0x7F)
    try rig.and(2, ~0x02)
    #expect(rig.firstLong == 0)
}

@Test func whatIsKeptAndWhatIsNot() throws {
    var rig = Rig()
    // Of byte 1 the power bit, of byte 2 the line's bit; the DMA side and the command read 0.
    for register: UInt32 in 0..<4 { try rig.printer.writeByte(0xFF, register: register) }
    #expect(rig.firstLong == 0x0080_0200)
    #expect((4..<8).allSatisfy { rig.printer.readByte($0) == 0 })
    // The data register takes a long.
    for register: UInt32 in 4..<8 {
        #expect(throws: Printer.Unsupported.self) { try rig.printer.writeByte(0, register: register) }
    }
    rig.printer.reset()
    #expect(rig.firstLong == 0)
}
