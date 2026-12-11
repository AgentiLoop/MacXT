import Testing
import MB8795Ethernet

@Test func registerAndInterruptContract() throws {
    var chip = Ethernet()
    var interrupts: UInt32 = 0
    #expect(try chip.readByte(at: 0x02006000) == 0x80)
    chip.writeByte(0x80, at: 0x02006001, interrupts: &interrupts)
    #expect(interrupts & Ethernet.transmitInterrupt != 0)
    chip.writeByte(0x55, at: 0x02006008, interrupts: &interrupts)
    #expect(try chip.readByte(at: 0x02006008) == 0x55)
    #expect(throws: Ethernet.BusError.self) { try chip.readByte(at: 0) }
    #expect(Ethernet.register(0x02006010) == nil)
    #expect(Ethernet.register(0x02006010, turbo: true) == 0)
}
