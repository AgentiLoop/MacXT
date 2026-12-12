import Foundation
import Testing
import SCSITargetKit
import NCR53C90SCSI

@Test func fifoAndTargetBoundary() throws {
    let disk = try SCSITarget(image: Data(repeating: 0xA5, count: 512), medium: .disk)
    var chip = ESP(is53C90A: true, targets: [0: disk])
    var interrupts: UInt32 = 0
    #expect(chip[target: 0]?.blockCount == 1)
    try chip.writeByte(0xA5, at: 0x02014002, interrupts: &interrupts)
    #expect(try chip.readByte(at: 0x02014007, interrupts: &interrupts) == 1)
    #expect(try chip.readByte(at: 0x02014002, interrupts: &interrupts) == 0xA5)
    chip.reset(interrupts: &interrupts)
    #expect(chip[target: 0]?.hasMedia == true)
    #expect(chip.dmaIdle)
    #expect(throws: ESP.BusError.self) { try chip.readByte(at: 0, interrupts: &interrupts) }
}
