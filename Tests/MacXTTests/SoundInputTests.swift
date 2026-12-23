import EmulatorAudio
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private final class Counter: SoundSource, @unchecked Sendable {
    var next: UInt8 = 0
    func begin() {}
    func end() {}
    func take(_ count: Int) -> [UInt8] { (0..<count).map { _ in next &+= 1; return next } }
}

/// The driver's set-up: two buffers of 128 bytes, the second chained, as traced in NEXTSTEP 3.3.
@Test(arguments: MachineType.allCases) func recordedSoundGoesFromBufferToBuffer(board: MachineType) throws {
    var rom = [UInt8](repeating: 0, count: 131_072)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    var bus = try NeXTBus(rom: Data(rom), machine: board)
    bus.soundSource = Counter()
    let first: UInt32 = 0x0400_1000, second: UInt32 = 0x0400_3000, csr: UInt32 = 0x0200_0080, interrupt: UInt32 = 1 << 22
    try bus.writeLong(0x0014_0000, at: csr)
    for (offset, address) in [first, first + 128, second, second + 128].enumerated() { try bus.writeLong(address, at: 0x0200_4080 + UInt32(offset) * 4) }
    try bus.writeLong(0x0007_0000, at: csr)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try bus.writeByte(0x08, at: 0x0200_E000)
    try bus.writeByte(0x0B, at: 0x0200_E003)
    try bus.writeLong(0, at: 0x0200_E004)
    #expect(bus.soundInputRunning)
    func pass(_ microseconds: Int, _ bus: inout NeXTBus) throws { try bus.advance(instructions: bus.instructions(forMicroseconds: microseconds)) }
    try pass(15_000, &bus)
    #expect(try bus.longRead(at: 0x0200_7000) & interrupt == 0)
    try pass(1_500, &bus)
    #expect(try bus.longRead(at: 0x0200_7000) & interrupt != 0)
    #expect(try bus.longRead(at: 0x0200_4080) == second)
    for index in 0..<128 { #expect(try bus.readByte(at: first + UInt32(index)) == UInt8(index + 1)) }
    // Nobody chains a third: the second is filled, and then a block is lost.
    try pass(16_000, &bus)
    #expect(try bus.readByte(at: second + 127) == 0 && bus.readByte(at: second + 126) == 255)
    #expect(try bus.readByte(at: 0x0200_E000) == 0x08)
    try pass(2_000, &bus)
    #expect(try bus.readByte(at: 0x0200_E000) == 0x0A)
    #expect(try bus.readByte(at: second + 128) == 0)
}

@MainActor @Test func theMicrophoneSettingIsKept() throws {
    let session = EmulatorSession(arguments: ["MacXT"])
    #expect(session.microphoneOn && session.setup.microphone == nil)
    let cli = EmulatorSession(arguments: ["MacXT", "--no-microphone"])
    #expect(!cli.microphoneOn && cli.setup.microphone == false)
    let again = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(cli.setup))
    session.setup = again
    #expect(!session.microphoneOn)
}
