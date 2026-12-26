import Foundation
import Testing
import NeXTdimension

// MacXT_pre2 keeps only the host interrupt request, not the unused bits of this register.
@Test(arguments: [UInt32(0), 1, 2, 0x8000_0000, 0xFFFF_FFFE, 0xFFFF_FFFF])
func hostInterruptRegisterKeepsOnlyItsRequest(writtenValue: UInt32) {
    var board = DimensionBoard(rom: Data())
    board.nbicWrite(0x80, 0xEC)
    board.writeLong(writtenValue, at: 0xFF80_0010)
    let expectedRequest = writtenValue & 1

    #expect(board.longRead(at: 0xFF80_0010) == expectedRequest)
    #expect(board.longRead(at: 0x2F80_0010) == expectedRequest)
    #expect(board.readWord(at: 0xFF80_0010) == 0)
    #expect(board.readWord(at: 0xFF80_0012) == UInt16(expectedRequest))
    #expect(board.readByte(at: 0xFF80_0010) == 0)
    #expect(board.readByte(at: 0xFF80_0011) == 0)
    #expect(board.readByte(at: 0xFF80_0012) == 0)
    #expect(board.readByte(at: 0xFF80_0013) == UInt8(expectedRequest))
    #expect(board.nbicRead(0xE8) == (expectedRequest == 1 ? 0x80 : 0))
    #expect(board.ndIRQ == (expectedRequest == 1))

    board.nbicWrite(0, 0xEC)
    #expect(!board.ndIRQ)
    #expect(board.longRead(at: 0xFF80_0010) == expectedRequest)
    #expect(board.nbicRead(0xE8) == (expectedRequest == 1 ? 0x80 : 0))

    board.resetRegisters()
    #expect(board.longRead(at: 0xFF80_0010) == 0)
    #expect(board.nbicRead(0xE8) == 0 && !board.ndIRQ)
}

@Test func unusedInterruptBitsDoNotKeepARequestPending() {
    var board = DimensionBoard(rom: Data())
    board.nbicWrite(0x80, 0xEC)
    board.writeLong(.max, at: 0xFF80_0010)
    #expect(board.ndIRQ)
    board.writeLong(2, at: 0xFF80_0010)
    #expect(board.longRead(at: 0xFF80_0010) == 0)
    #expect(board.nbicRead(0xE8) == 0 && !board.ndIRQ)
}
