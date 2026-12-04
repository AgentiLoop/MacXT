import Testing
@testable import MacXT

private func sendDSPWord(_ word: UInt32, to port: inout DSPHostInterface) {
    port.writeHost(UInt8(truncatingIfNeeded: word >> 16), register: 5)
    port.writeHost(UInt8(truncatingIfNeeded: word >> 8), register: 6)
    port.writeHost(UInt8(truncatingIfNeeded: word), register: 7)
}

@Test func dspInterfaceResetAndReadOnlyRegisters() {
    var port = DSPHostInterface()
    #expect((0..<8).map { port.readHost(UInt32($0)) } == [0, 0x12, 6, 0x0F, 0, 0, 0, 0])
    port.writeHost(0xFF, register: 2)
    port.writeHost(0xFF, register: 4)
    #expect(port.status == 6)
    #expect(port.readHost(4) == 0)
    port.writeHost(0x42, register: 0x0200_9FFB)
    #expect(port.readHost(3) == 0x42)
    port.reset()
    #expect(port.vector == 0x0F)
    #expect(port.dspStatus == 2)
    #expect(!port.hostInterrupt)
}

@Test func dspInterfaceHostTransmitDoubleBuffer() {
    var port = DSPHostInterface()
    port.writeHost(2, register: 0)
    #expect(port.hostInterrupt)
    port.writeHost(0x12, register: 5)
    port.writeHost(0x34, register: 6)
    #expect(port.dspStatus & 1 == 0)
    port.writeHost(0x56, register: 7)
    #expect(port.status & 6 == 2)
    #expect(port.dspStatus & 1 == 1)
    sendDSPWord(0xABCDEF, to: &port)
    #expect(port.status & 6 == 0)
    #expect(!port.hostInterrupt)
    #expect(port.readDSPData() == 0x123456)
    #expect(port.status & 6 == 2)
    #expect(port.hostInterrupt)
    #expect(port.readDSPData() == 0xABCDEF)
    #expect(port.status & 6 == 6)
    #expect(port.dspStatus & 1 == 0)
}

@Test func dspInterfaceDSPTransmitDoubleBuffer() {
    var port = DSPHostInterface()
    port.writeHost(1, register: 0)
    port.writeDSPData(0xFF123456)
    port.writeDSPData(0xABCDEF)
    #expect(port.dspStatus & 2 == 0)
    #expect(port.hostInterrupt)
    #expect(port.readHost(5) == 0x12)
    #expect(port.readHost(6) == 0x34)
    #expect(port.status & 1 == 1)
    #expect(port.readHost(7) == 0x56)
    #expect(port.dspStatus & 2 == 2)
    #expect(port.hostInterrupt)
    #expect(port.readHost(5) == 0xAB)
    #expect(port.readHost(6) == 0xCD)
    #expect(port.readHost(7) == 0xEF)
    #expect(!port.hostInterrupt)
}

@Test func dspInterfaceFlagsCommandsAndInterruptMasks() {
    var port = DSPHostInterface()
    port.writeHost(0x1C, register: 0)
    #expect(port.control == 0x18)
    #expect(port.dspStatus & 0x18 == 0x18)
    port.writeDSPControl(0xFF)
    #expect(port.dspControl == 0x1F)
    #expect(port.status & 0x18 == 0x18)
    #expect(port.transmitInterrupt)
    #expect(!port.receiveInterrupt)
    sendDSPWord(123, to: &port)
    #expect(port.receiveInterrupt)
    port.writeHost(0xFF, register: 1)
    #expect(port.command == 0x9F)
    #expect(port.commandInterrupt)
    #expect(port.acknowledgeCommand() == 62)
    #expect(port.command == 0x1F)
    #expect(!port.commandInterrupt)
    #expect(port.acknowledgeCommand() == nil)
    port.writeDSPControl(0)
    #expect(!port.receiveInterrupt)
    #expect(!port.transmitInterrupt)
    #expect(port.status & 0x18 == 0)
}

@Test func dspInterfaceInitFlushesBothDirections() {
    var port = DSPHostInterface()
    sendDSPWord(1, to: &port)
    sendDSPWord(2, to: &port)
    port.writeDSPData(3)
    port.writeDSPData(4)
    port.writeHost(0x83, register: 0)
    #expect(port.control == 3)
    #expect(port.status & 7 == 6)
    #expect(port.dspStatus & 3 == 2)
    sendDSPWord(5, to: &port)
    #expect(port.readDSPData() == 5)
    port.writeDSPData(6)
    #expect(port.readHost(7) == 6)
    #expect(port.status & 1 == 0)
}

@Test(arguments: UInt8(0)...3) func dspInterfaceDMAMode(mode: UInt8) {
    var port = DSPHostInterface()
    port.writeHost((mode << 5) | 2, register: 0)
    #expect(port.dmaWordBytes == (mode == 0 ? 0 : 4 - Int(mode)))
    #expect(port.dmaDirection == 2)
    #expect(port.status & 0x40 == (mode == 0 ? 0 : 0x40))
    port.writeHost(0, register: 0)
    #expect(port.status & 0x40 == 0)
}

@Test func dspInterfaceBootstrapEarlyCompletionAndReset() {
    var port = DSPHostInterface()
    port.beginHostBootstrap()
    sendDSPWord(0x123456, to: &port)
    #expect(port.bootstrapCount == 1)
    #expect(port.bootstrapProgram[0] == 0x123456)
    #expect(port.dspStatus & 1 == 0)
    #expect(!port.bootstrapComplete)
    port.writeHost(8, register: 0)
    #expect(port.bootstrapComplete)
    #expect(!port.bootstrapLoading)
    sendDSPWord(0xABCDEF, to: &port)
    #expect(port.bootstrapCount == 1)
    #expect(port.readDSPData() == 0xABCDEF)
    port.reset()
    #expect(port.bootstrapCount == 0)
    #expect(!port.bootstrapComplete)
    #expect(port.bootstrapProgram[0] == 0x123456)
}

@Test func dspInterfaceBootstrapFullProgramAndValueSemantics() {
    var port = DSPHostInterface()
    port.beginHostBootstrap()
    for word in UInt32(0)..<512 { sendDSPWord(word | 0xA00000, to: &port) }
    #expect(port.bootstrapCount == 512)
    #expect(port.bootstrapComplete)
    #expect(port.bootstrapProgram[511] == 0xA001FF)
    sendDSPWord(0x123456, to: &port)
    #expect(port.bootstrapCount == 512)
    #expect(port.readDSPData() == 0x123456)
    var copy = port
    copy.beginHostBootstrap()
    sendDSPWord(0xFFFFFF, to: &copy)
    #expect(copy.bootstrapProgram[0] == 0xFFFFFF)
    #expect(port.bootstrapProgram[0] == 0xA00000)
}
