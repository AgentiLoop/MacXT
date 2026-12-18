import Foundation
import MetalKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func syntheticROM() -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    // SSP = $04010000, PC = $00000100; MOVE.B #$1B,$0B000000; STOP #$2700.
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x10C, with: [0x13, 0xFC, 0, 0x1B, 0x0B, 0, 0, 0, 0x4E, 0x72, 0x27, 0])
    return Data(rom)
}

@Test func rejectsInvalidROM() {
    #expect(throws: MachineError.self) { try NeXTBus(rom: Data(repeating: 0, count: 8)) }
}

@Test func memoryMapAndBigEndianAccess() throws {
    var bus = try NeXTBus(rom: syntheticROM())
    #expect(try bus.longRead(at: 0) == 0x0401_0000)
    #expect(try bus.longRead(at: 0x0100_0004) == 0x100)
    try bus.writeLong(0x1234_ABCD, at: NeXTBus.ramBase)
    #expect(try bus.readByte(at: NeXTBus.ramBase) == 0x12)
    #expect(try bus.readWord(at: NeXTBus.ramBase + 2) == 0xABCD)
    #expect(try bus.longRead(at: NeXTBus.ramBase) == 0x1234_ABCD)
    try bus.writeByte(0x67, at: 0x07FF_FFFF)
    #expect(try bus.readByte(at: 0x07FF_FFFF) == 0x67)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0800_0000) }
    #expect(throws: MachineError.self) { try bus.writeByte(0, at: 0) }
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_0000) }
    #expect(throws: MachineError.self) { try bus.writeByte(0, at: 0x0B04_0000) }
}

@Test func pixelOrderAndPaddedScanlines() throws {
    var bus = try NeXTBus(rom: syntheticROM())
    try bus.writeByte(0x1B, at: NeXTBus.videoBase)
    try bus.writeByte(0xFF, at: NeXTBus.videoBase + 280)
    try bus.writeByte(0xC0, at: NeXTBus.videoBase + 288)
    let pixels = bus.rgbaFrame()
    #expect([pixels[0], pixels[4], pixels[8], pixels[12]] == [255, 170, 85, 0])
    #expect(pixels[3] == 255)
    #expect(pixels[1120 * 4] == 0)
    #expect(pixels[1120 * 4 + 4] == 255)
    #expect(pixels.count == 1120 * 832 * 4)
}

@Test(arguments: CPUModel.allCases) func sharedCPUResetAndExecution(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: syntheticROM(), model: model)
    #expect(machine.cpu.programCounter == 0x100)
    try machine.run(instructions: 1)
    #expect(machine.instructions == 1)
    #expect(machine.cpu.programCounter == 0x108)
    #expect(machine.bus.video[0] == 0x1B)
    try machine.run(instructions: 10)
    #expect(machine.cpu.isStopped)
    #expect(machine.instructions == 2)
    try machine.reset()
    #expect(machine.instructions == 0)
    #expect(machine.cpu.programCounter == 0x100)
    #expect(!machine.cpu.isStopped)
}

@Test @MainActor func metalRendersNativeAndCustomHostSizes() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device)
    var bus = try NeXTBus(rom: syntheticROM())
    // Black top-left quadrant, white elsewhere makes orientation and upload observable.
    for y in 0..<416 {
        for x in 0..<140 { bus.video[y * NeXTBus.videoStride + x] = 0xFF }
    }
    renderer.upload(bus.rgbaFrame())
    for (width, height) in [(1120, 832), (1024, 768), (1440, 1080), (1920, 1080)] {
        let image = try renderer.renderOffscreen(width: width, height: height)
        let topLeft = (height / 4 * width + width / 4) * 4
        let bottomRight = (height * 3 / 4 * width + width * 3 / 4) * 4
        #expect(image[topLeft] == 0)
        #expect(image[bottomRight] == 255)
        #expect(image[bottomRight + 3] == 255)
        #expect(image.count == width * height * 4)
    }
}
