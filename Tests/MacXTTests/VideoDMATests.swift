import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func videoDMAROM(_ program: [UInt8] = [0x4E, 0x70]) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

@Test(arguments: CPUModel.allCases) func videoDMAPointerAccesses(model: CPUModel) throws {
    var bus = try NeXTBus(rom: videoDMAROM(), model: model)
    let values: [UInt32] = [0x0123_4567, 0x89AB_CDEF, 0xFFFF_FFFF, 0x7654_3210]
    for index in 0..<4 {
        let address = UInt32(0x0200_4180 + index * 4)
        #expect(try bus.longRead(at: address) == 0)
        try bus.writeLong(values[index], at: address)
    }
    // Unsupported widths/alignment must fail without changing any pointer.
    for address in UInt32(0x0200_4180)..<0x0200_4190 {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.readWord(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
        #expect(throws: MachineError.self) { try bus.writeWord(0, at: address) }
        if address & 3 != 0 {
            #expect(throws: MachineError.self) { try bus.longRead(at: address) }
            #expect(throws: MachineError.self) { try bus.writeLong(0, at: address) }
        }
    }
    // Unassigned neighbours and the high alias. (The saved copies before $02004180 and the
    // next register at $02004380 are the video channel's, as for every channel.)
    for address: UInt32 in [0x0200_4190, 0x8200_4180, 0x0200_0020] {
        #expect(throws: MachineError.self) { try bus.longRead(at: address) }
        #expect(throws: MachineError.self) { try bus.writeLong(0, at: address) }
    }
    for index in 0..<4 {
        #expect(try bus.longRead(at: UInt32(0x0200_4180 + index * 4)) == values[index])
    }
    #expect(bus.interruptLevel == 0)
}

@Test(arguments: CPUModel.allCases) func videoDMAPointerReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: videoDMAROM(), model: model)
    for guest in [false, true] {
        for index in 0..<4 {
            try machine.bus.writeLong(.max, at: UInt32(0x0200_4180 + index * 4))
        }
        try machine.bus.writeLong(0x1234_5678, at: NeXTBus.ramBase)
        try machine.bus.writeByte(0x1B, at: NeXTBus.videoBase)
        if guest {
            try machine.run(instructions: 1)
            #expect(machine.cpu.programCounter == 0x102)
        } else {
            try machine.reset()
        }
        // A DMA reset clears only the CSRs; the pointers keep their values.
        for index in 0..<4 {
            #expect(try machine.bus.longRead(at: UInt32(0x0200_4180 + index * 4)) == .max)
        }
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
        #expect(machine.bus.video[0] == 0x1B)
    }
}

@Test(arguments: CPUModel.allCases) func cpuExecutesVideoDMAPointers(model: CPUModel) throws {
    var program: [UInt8] = []
    for index in UInt8(0)..<4 {
        // MOVE.L #$123456xx,register; MOVE.L register,RAM+offset.
        let lane = index * 4
        program += [0x23, 0xFC, 0x12, 0x34, 0x56, index, 2, 0, 0x41, 0x80 + lane]
        program += [0x23, 0xF9, 2, 0, 0x41, 0x80 + lane, 4, 0, 0, lane]
    }
    program += [0x4E, 0x72, 0x27, 0]
    let machine = try NeXTMachine(rom: videoDMAROM(program), model: model)
    try machine.run(instructions: 20)
    #expect(machine.instructions == 9 && machine.cpu.isStopped)
    for index in UInt32(0)..<4 {
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase + index * 4) == 0x1234_5600 + index)
    }
}
// The video interrupt: 68 Hz, armed by limit $EA.
@Test func videoRetraceInterruptNeedsTheArmedLimit() throws {
    var bus = try NeXTBus(rom: videoDMAROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 32_000) { try bus.tick() } // two retraces
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // NeXT's RETRACE_LIMIT and no other limit asks for it.
    try bus.writeLong(0xEB, at: 0x0200_4184)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 16_000) { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeLong(0xEA, at: 0x0200_4184)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 16_000) { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_7000) == 0x20)
    #expect(try bus.longRead(at: 0x0200_0180) == 0x0800_0000)
    #expect(bus.interruptLevel == 3)
    try bus.writeLong(0x0010_0000, at: 0x0200_0180) // reset clears COMPLETE and the interrupt
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 8_000) { try bus.tick() } // before the next retrace
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 8_000) { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_7000) == 0x20)
}
