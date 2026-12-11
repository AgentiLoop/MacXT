import Testing
import NeXTPrinterInterface

@Test func printerDecodesEightRegistersEverySixteenBytes() {
    #expect(Printer.register(0x0200_F000) == 0)
    #expect(Printer.register(0x0200_F007) == 7)
    #expect(Printer.register(0x0200_F008) == nil)
    #expect(Printer.register(0x0200_FFF3) == 3)
    #expect(Printer.register(0x0201_0000) == nil)
}

@Test func printerLoopbackReceivesCommandData() throws {
    var printer = Printer(), interrupts: UInt32 = 0
    try printer.writeByte(0xC4, register: 3, interrupts: &interrupts)
    try printer.writeData(0x1234_5678, interrupts: &interrupts) // transmitter off: ignored
    #expect(interrupts == 0)
    try printer.writeByte(0x03, register: 2, interrupts: &interrupts) // enable + loopback
    try printer.writeData(0x1234_5678, interrupts: &interrupts)
    #expect(interrupts == Printer.interrupt)
    #expect(printer.readByte(1, interrupts: &interrupts) == 0x0C) // interrupt + data available
    #expect(printer.readByte(3, interrupts: &interrupts) == 0xC4)
    #expect(printer.readByte(4, interrupts: &interrupts) == 0x12)
    #expect(printer.readByte(1, interrupts: &interrupts) == 0) // reading data acknowledged it
    #expect(interrupts == 0)
}

@Test func printerDataRequestIsUnsupportedAndDisableResets() throws {
    var printer = Printer(), interrupts: UInt32 = 0
    try printer.writeByte(0x03, register: 2, interrupts: &interrupts)
    try printer.writeByte(0x07, register: 3, interrupts: &interrupts)
    #expect(throws: Printer.Unsupported.dataRequest) { try printer.writeData(0, interrupts: &interrupts) }
    try printer.writeByte(0x0F, register: 3, interrupts: &interrupts)
    try printer.writeData(0, interrupts: &interrupts) // underrun
    #expect(printer.readByte(0, interrupts: &interrupts) == 0x20)
    try printer.writeByte(0x01, register: 2, interrupts: &interrupts) // transmitter off
    #expect(printer.readByte(0, interrupts: &interrupts) == 0)
    #expect(printer.readByte(2, interrupts: &interrupts) == 0)
    #expect(interrupts == 0)
}
