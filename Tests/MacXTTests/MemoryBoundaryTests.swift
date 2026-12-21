import Foundation
import Testing
@testable import MacXTMachine

// Boundary matrix adapted from MacXT2/Tests/NeXTHardwareTests/MemoryBoundaryTests.swift.
// Keep MacXT's map: ROM windows end rather than wrap, RAM is contiguous, and colour
// and Turbo video repeat within 16 MiB windows. No empty RAM banks are assumed.
@Suite struct MemoryBoundaryTests {
    private func expectFault(at address: UInt32, write: Bool, board: MachineType,
                             _ access: () throws -> Void) {
        do {
            try access()
            Issue.record("Expected a memory boundary fault at \(String(address, radix: 16))")
        } catch let error as NeXTBusError {
            #expect(board != .cube)
            #expect(error.address == address && error.write == write)
        } catch MachineError.unmapped(let faultAddress, let faultIsWrite) {
            #expect(board == .cube)
            #expect(faultAddress == address && faultIsWrite == write)
        } catch {
            Issue.record("Unexpected boundary error: \(error)")
        }
    }

    @Test(arguments: MachineType.allCases)
    func ramAndVideoAccessesAgreeWithBytes(board: MachineType) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x2_0000), machine: board)
        let ramEnd = NeXTBus.ramBase + UInt32(bus.ramBytes.count)
        let videoBase: UInt32 = board.isTurbo ? 0x0C00_0000 : board.isColor ? 0x2C00_0000 : 0x0B00_0000
        let videoEnd = videoBase + UInt32(bus.video.count)
        // Page and interior RAM boundaries, plus the first and last complete cells.
        var boundaries = [NeXTBus.ramBase + 4, NeXTBus.ramBase + 0x1000,
                          NeXTBus.ramBase + (board.isTurbo ? 0x0200_0000 : 0x0100_0000),
                          ramEnd - 4, videoBase + 4, videoEnd - 4]
        // On Turbo boards, RAM ends exactly where video begins.
        if board.isTurbo { boundaries.append(ramEnd) }
        if board.isTurbo || board.isColor {
            boundaries += [videoEnd, videoBase + 0x0100_0000 - UInt32(bus.video.count)]
        }
        for boundary in boundaries {
            for width in [2, 4] {
                for trailing in 0...width {
                    let address = boundary - UInt32(trailing)
                    let original: [UInt8] = width == 2 ? [0x12, 0x34] : [0x12, 0x34, 0x56, 0x78]
                    for (index, byte) in original.enumerated() {
                        try bus.writeByte(byte, at: address + UInt32(index))
                    }
                    if width == 2 {
                        #expect(try bus.readWord(at: address) == 0x1234)
                        try bus.writeWord(0xABCD, at: address)
                    } else {
                        #expect(try bus.longRead(at: address) == 0x1234_5678)
                        try bus.writeLong(0xABCD_EF90, at: address)
                    }
                    let replacement: [UInt8] = width == 2 ? [0xAB, 0xCD] : [0xAB, 0xCD, 0xEF, 0x90]
                    for (index, byte) in replacement.enumerated() {
                        let location = address + UInt32(index)
                        #expect(try bus.readByte(at: location) == byte)
                        if board.isTurbo || board.isColor, location >= videoBase {
                            let canonical = videoBase + (location - videoBase) % UInt32(bus.video.count)
                            #expect(try bus.readByte(at: canonical) == byte)
                        }
                    }
                }
            }
        }
    }

    @Test(arguments: MachineType.allCases)
    func unmappedBoundariesKeepTheWrittenPrefix(board: MachineType) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x2_0000), machine: board)
        let videoBase: UInt32 = board.isTurbo ? 0x0C00_0000 : board.isColor ? 0x2C00_0000 : 0x0B00_0000
        let videoWindowBytes: UInt32 = board.isTurbo || board.isColor ? 0x0100_0000 : UInt32(bus.video.count)
        var boundaries = [videoBase + videoWindowBytes]
        if !board.isTurbo { boundaries.append(NeXTBus.ramBase + UInt32(bus.ramBytes.count)) }
        for boundary in boundaries {
            for width in [2, 4] {
                for validBytes in 0...width {
                    let address = boundary - UInt32(validBytes)
                    for offset: UInt32 in 1...5 { try bus.writeByte(0xA5, at: boundary - offset) }
                    if validBytes == width {
                        if width == 2 { #expect(try bus.readWord(at: address) == 0xA5A5) }
                        else { #expect(try bus.longRead(at: address) == 0xA5A5_A5A5) }
                    } else {
                        expectFault(at: boundary, write: false, board: board) {
                            if width == 2 { _ = try bus.readWord(at: address) }
                            else { _ = try bus.longRead(at: address) }
                        }
                    }
                    let store = {
                        if width == 2 { try bus.writeWord(0x1234, at: address) }
                        else { try bus.writeLong(0x1234_5678, at: address) }
                    }
                    if validBytes == width { try store() }
                    else { expectFault(at: boundary, write: true, board: board, store) }
                    let bytes: [UInt8] = [0x12, 0x34, 0x56, 0x78]
                    for index in 0..<validBytes {
                        #expect(try bus.readByte(at: address + UInt32(index)) == bytes[index])
                    }
                    #expect(try bus.readByte(at: address - 1) == 0xA5)
                }
            }
        }
    }

    @Test(arguments: MachineType.allCases, [0x1_0000, 0x2_0000])
    func romWindowsEndWithoutWrapping(board: MachineType, imageSize: Int) throws {
        var rom = Data(repeating: 0, count: imageSize)
        rom.replaceSubrange(0..<4, with: [0x34, 0x56, 0x78, 0x9A])
        rom.replaceSubrange((imageSize - 4)..<imageSize, with: [0xAB, 0xCD, 0xEF, 0x12])
        var bus = try NeXTBus(rom: rom, machine: board)
        for base: UInt32 in [0, 0x0100_0000] {
            #expect(try bus.longRead(at: base) == 0x3456_789A)
            #expect(try bus.longRead(at: base + UInt32(imageSize) - 4) == 0xABCD_EF12)
            if imageSize == 0x1_0000 {
                // Short images are zero-padded, not repeated into the second 64 KiB.
                #expect(try bus.readWord(at: base + 0xFFFF) == 0x1200)
                #expect(try bus.longRead(at: base + 0xFFFD) == 0xCDEF_1200)
                #expect(try bus.longRead(at: base + 0x1_0000) == 0)
            }
            let boundary = base + 0x2_0000
            for width in [2, 4] {
                for validBytes in 1..<width {
                    let address = boundary - UInt32(validBytes)
                    expectFault(at: boundary, write: false, board: board) {
                        if width == 2 { _ = try bus.readWord(at: address) }
                        else { _ = try bus.longRead(at: address) }
                    }
                    do {
                        if width == 2 { try bus.writeWord(0xFFFF, at: address) }
                        else { try bus.writeLong(0xFFFF_FFFF, at: address) }
                        Issue.record("Expected a read-only ROM fault")
                    } catch MachineError.readOnly(let faultAddress) {
                        #expect(faultAddress == address)
                    }
                    #expect(try bus.longRead(at: boundary - 4) == (imageSize == 0x2_0000 ? 0xABCD_EF12 : 0))
                }
            }
        }
    }
}
