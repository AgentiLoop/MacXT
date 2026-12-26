import EmulatorMedia
import Foundation
import SCSITargetKit
import Testing

// Adapted scenarios from MacXT2's SCSIDiskMetadataTests, using MacXT's CDB LUN bits.
@Test(arguments: [UInt8(1), 7])
func absentLUNSenseDoesNotConsumeExistingUnitSense(lun: UInt8) throws {
    var target = try SCSITarget(image: Data(repeating: 0xA5, count: 1024), medium: .disk)
    let request: [UInt8] = [3, lun << 5, 0, 0, 18, 0]
    let expected: [UInt8] = [0x70, 0, 5, 0, 0, 0, 0, 10, 0, 0, 0, 0, 0x25, 0, 0, 0, 0, 0]
    #expect(target.execute(request).data == Data(expected))
    // Retain both the existing unit's sense and its valid information field.
    #expect(target.execute([0x28, 0, 0, 0, 0, 9, 0, 0, 1, 0]).status == 2)
    for allocation: UInt8 in [0, 1, 4, 18, 36, 255] {
        var cdb = request
        cdb[4] = allocation
        let reply = target.execute(cdb)
        #expect(reply.status == 0 && reply.dataOut == 0)
        #expect(reply.data == Data(expected.prefix(Int(allocation))))
    }
    let preserved = target.execute([3, 0, 0, 0, 18, 0])
    #expect(preserved.data == Data([0xF0, 0, 5, 0, 0, 0, 9, 10, 0, 0, 0, 0, 0x21, 0, 0, 0, 0, 0]))
    #expect(target.execute([3, 0, 0, 0, 18, 0]).data[2] == 0)
}

@Test(arguments: [UInt8(1), 7])
func absentLUNTransfersLeaveWritableImageUnchanged(lun: UInt8) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let image = Data(repeating: 0xA5, count: 1024)
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var target = try SCSITarget(writableDisk: url)
    let commands: [[UInt8]] = [
        [0, 0, 0, 0, 0, 0], [8, 0, 0, 0, 1, 0], [10, 0, 0, 0, 1, 0],
        [0x28, 0, 0, 0, 0, 0, 0, 0, 1, 0], [0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0]
    ]
    for var cdb in commands {
        cdb[1] = lun << 5
        let reply = target.execute(cdb)
        #expect(reply.status == 2 && reply.data.isEmpty && reply.dataOut == 0)
        let sense = target.execute([3, lun << 5, 0, 0, 18, 0]).data
        #expect(sense[2] == 5 && sense[12] == 0x25)
    }
    #expect(target.execute([8, 0, 0, 0, 1, 0]).data == image.prefix(512))
    #expect(try Data(contentsOf: url) == image)
}

@Test(arguments: [false, true])
func resetNotificationSurvivesInquiryAndAbsentLUNSense(cdROM: Bool) throws {
    var target = try SCSITarget(image: Data(repeating: 0, count: 2048), medium: cdROM ? .cdROM : .disk)
    for _ in 0..<2 {
        target.reset()
        for allocation: UInt8 in [0, 4, 36, 255] {
            #expect(target.execute([0x12, 0, 0, 0, allocation, 0]).status == 0)
        }
        #expect(target.execute([3, 0xE0, 0, 0, 18, 0]).data[12] == 0x25)
        #expect(target.execute([0, 0x20, 0, 0, 0, 0]).status == 2)
        let ready = target.execute([0, 0, 0, 0, 0, 0])
        #expect(ready.status == 2 && ready.data.isEmpty && ready.dataOut == 0)
        #expect(target.execute([0x12, 0, 0, 0, 36, 0]).status == 0)
        let sense = target.execute([3, 0, 0, 0, 18, 0]).data
        #expect(sense == Data([0x70, 0, 6, 0, 0, 0, 0, 10, 0, 0, 0, 0, 0x29, 0, 0, 0, 0, 0]))
        #expect(target.execute([3, 0, 0, 0, 18, 0]).data[2] == 0)
        #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 0)
    }
}

@Test func resetBlocksDataPhaseAndCanBeClearedByDirectSense() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let image = Data(repeating: 0x5A, count: 1024)
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var target = try SCSITarget(writableDisk: url)
    for cdb: [UInt8] in [[8, 0, 0, 0, 1, 0], [10, 0, 0, 0, 1, 0]] {
        target.reset()
        let reply = target.execute(cdb)
        #expect(reply.status == 2 && reply.data.isEmpty && reply.dataOut == 0)
        #expect(target.execute([3, 0, 0, 0, 18, 0]).data[12] == 0x29)
    }
    target.reset()
    #expect(target.execute([3, 0, 0, 0, 0, 0]).data.isEmpty)
    #expect(target.execute([8, 0, 0, 0, 1, 0]).data == image.prefix(512))
    #expect(try Data(contentsOf: url) == image)
}

@Test func mediaInsertionDoesNotCreateAResetNotification() throws {
    var target = try SCSITarget(cdROMDrive: nil)
    target.reset()
    #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 2)
    #expect(target.execute([3, 0, 0, 0, 18, 0]).data[12] == 0x29)
    #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 2)
    let emptyDriveSense = target.execute([3, 0, 0, 0, 18, 0]).data
    #expect(emptyDriveSense[2] == 2 && emptyDriveSense[12] == 0x3A)
    try target.insert(Media(data: Data(repeating: 0, count: 2048)))
    #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 0)
    // Insertion is not a bus reset, and must not cancel an already pending one either.
    target.reset()
    try target.insert(Media(data: Data(repeating: 0, count: 2048)))
    #expect(target.execute([0, 0, 0, 0, 0, 0]).status == 2)
    #expect(target.execute([3, 0, 0, 0, 18, 0]).data[12] == 0x29)
}
