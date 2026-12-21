import NCR53C90SCSI
import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func targetROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private struct PIOHost {
    var bus: NeXTBus
    let base: UInt32

    init(target: SCSITarget, model: CPUModel = .m68040) throws {
        bus = try NeXTBus(rom: targetROM(), model: model, scsiTargets: [0: target])
        base = model == .m68040 ? 0x0211_4000 : 0x0201_4000
        try write(8, 7) // initiator ID 7, image at ID 0
        try write(0x20, 0x20)
        try bus.writeLong(0x1000, at: 0x0200_7800)
    }

    mutating func write(_ register: UInt32, _ value: UInt8) throws {
        try bus.writeByte(value, at: base + register)
    }

    mutating func read(_ register: UInt32) throws -> UInt8 {
        try bus.readByte(at: base + register)
    }

    mutating func acknowledge(_ expected: UInt8) throws {
        #expect(try read(4) & 0x80 != 0)
        #expect(bus.interruptLevel == 3)
        #expect(try read(5) == expected)
        #expect(bus.interruptLevel == 0)
    }

    mutating func select(_ cdb: [UInt8], identify: UInt8? = 0x80, id: UInt8 = 0) throws {
        try write(4, id)
        if let identify { try write(2, identify) }
        for byte in cdb { try write(2, byte) }
        try write(3, identify == nil ? 0x41 : 0x42)
    }

    mutating func execute(_ cdb: [UInt8], count: Int = 0,
                          status: UInt8 = 0, identify: UInt8? = 0x80) throws -> Data {
        try select(cdb, identify: identify)
        #expect(try read(6) == 4)
        #expect(try read(7) == 0x80) // the step again, and an empty FIFO
        #expect(try read(4) & 7 == (count == 0 ? 3 : 1))
        try acknowledge(0x18)
        var data = Data()
        for index in 0..<count {
            try write(3, 0x10)
            #expect(try read(7) == 1)
            #expect(try read(4) & 7 == (index + 1 == count ? 3 : 1))
            try acknowledge(0x10)
            data.append(try read(2))
        }
        try write(3, 0x11)
        #expect(try read(4) & 7 == 7)
        #expect(try read(7) == 2)
        try acknowledge(8)
        #expect(try read(2) == status)
        #expect(try read(2) == 0) // COMMAND COMPLETE
        try write(3, 0x12)
        try acknowledge(0x20)
        #expect(try read(4) & 7 == 0)
        #expect(try read(7) == 0)
        return data
    }
}

@Test(arguments: CPUModel.allCases)
func espTargetPIOReadAndCompletion(model: CPUModel) throws {
    let image = Data((0..<1024).map { UInt8(truncatingIfNeeded: $0 * 13) })
    var host = try PIOHost(target: SCSITarget(image: image, medium: .disk), model: model)
    // The programmed DMA count is not consumed by non-DMA transfer information.
    try host.write(0, 0x34)
    try host.write(1, 0x12)
    try host.write(3, 0x80)
    let block = try host.execute([0x08, 0, 0, 1, 1, 0], count: 512)
    #expect(block == image.subdata(in: 512..<1024))
    #expect(try host.read(0) == 0x34)
    #expect(try host.read(1) == 0x12)
    _ = try host.execute([0, 0, 0, 0, 0, 0], identify: nil)
    let capacity = try host.execute([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0], count: 8)
    #expect(capacity == Data([0, 0, 0, 1, 0, 0, 2, 0]))
}

@Test func espTargetSenseAndIdentify() throws {
    var host = try PIOHost(target: SCSITarget(image: Data(repeating: 0, count: 512), medium: .disk))
    _ = try host.execute([0x0A, 0, 0, 0, 1, 0], status: 2)
    let sense = try host.execute([3, 0, 0, 0, 18, 0], count: 18)
    #expect(sense[2] == 7 && sense[12] == 0x27)
    _ = try host.execute([0, 0, 0, 0, 0, 0], status: 2, identify: 0x81)
    let lunSense = try host.execute([3, 0, 0, 0, 18, 0], count: 18)
    #expect(lunSense[2] == 5 && lunSense[12] == 0x25)
    let inquiry = try host.execute([0x12, 0, 0, 0, 36, 0], count: 36, identify: 0xC1)
    #expect(inquiry[0] == 0x7F)
    _ = try host.execute([0xFF, 0, 0, 0, 0, 0], status: 2)
    _ = try host.execute([0x12], status: 2) // truncated CDB never crashes
    #expect(throws: ESP.Unsupported.self) { try host.select([0, 0, 0, 0, 0, 0], identify: 0) }
}

@Test func espTargetFIFOFillsAndOverflows() throws {
    var host = try PIOHost(target: SCSITarget(image: Data((0..<512).map { UInt8(truncatingIfNeeded: $0) }), medium: .disk))
    try host.select([8, 0, 0, 0, 1, 0])
    try host.acknowledge(0x18)
    for _ in 0..<16 {
        try host.write(3, 0x10)
        try host.acknowledge(0x10)
    }
    #expect(try host.read(7) == 16)
    try host.write(3, 0x10) // a seventeenth byte replaces the sixteenth: gross error
    #expect(try host.read(4) & 0x40 != 0)
    try host.acknowledge(0x10)
    #expect(try host.read(4) & 0x40 == 0)
    for value: UInt8 in 0..<15 { #expect(try host.read(2) == value) }
    #expect(try host.read(2) == 16)
    // A command of the disconnected state is illegal while a target is selected, and the
    // target's command goes on.
    try host.write(3, 0x41)
    try host.acknowledge(0x40)
    try host.write(3, 0x10)
    try host.acknowledge(0x10)
    #expect(try host.read(2) == 17)
    // Status and message are not to be had in the middle of the data.
    #expect(throws: ESP.Unsupported.self) { try host.write(3, 0x11) }
    try host.write(3, 0x90)
    #expect(try host.read(4) & 0x80 == 0) // waits for the board's DMA mode
}

@Test func espTargetResetAndAbsentIDs() throws {
    let target = try SCSITarget(image: Data(repeating: 0, count: 512), medium: .disk)
    var host = try PIOHost(target: target)
    for id: UInt8 in [1, 7] {
        try host.select([0, 0, 0, 0, 0, 0], id: id)
        #expect(try host.read(6) == 0)
        try host.acknowledge(0x20)
        try host.write(3, 1)
    }
    try host.write(8, 0) // the chip cannot select its own ID
    try host.select([0, 0, 0, 0, 0, 0])
    try host.acknowledge(0x20)
    try host.write(3, 1)
    try host.write(8, 7)
    _ = try host.execute([0x0A, 0, 0, 0, 1, 0], status: 2)
    try host.select([8, 0, 0, 0, 1, 0])
    try host.acknowledge(0x18)
    try host.write(3, 0x10)
    try host.acknowledge(0x10)
    try host.write(3, 3) // a bus reset ends the command and clears the sense; the image stays
    try host.acknowledge(0x80)
    #expect(try host.read(7) == 1) // the FIFO is not the bus's to reset
    try host.write(3, 1)
    try host.write(3, 0x10)
    try host.acknowledge(0x40)
    let sense = try host.execute([3, 0, 0, 0, 18, 0], count: 18)
    #expect(sense[2] == 0 && sense[12] == 0)
    let machine = try NeXTMachine(rom: targetROM(), model: .m68040, scsiTargets: [0: target])
    try machine.reset()
    host.bus = machine.bus
    try host.write(8, 7)
    try host.write(0x20, 0x20)
    try host.bus.writeLong(0x1000, at: 0x0200_7800)
    _ = try host.execute([0x12, 0, 0, 0, 36, 0], count: 36)
    let absentSense = try host.execute([3, 0, 0, 0, 18, 0], count: 18, identify: 0x81)
    #expect(absentSense[2] == 5 && absentSense[12] == 0x25)
    _ = try host.execute([0, 0, 0, 0, 0, 0], status: 2)
    let resetSense = try host.execute([3, 0, 0, 0, 18, 0], count: 18)
    #expect(resetSense[2] == 6 && resetSense[12] == 0x29)
    _ = try host.execute([0, 0, 0, 0, 0, 0])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"] != nil))
func espTargetSuppliedMediaPIOReadback() throws {
    let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"]))
    for name in ["user.iso", "developer.iso"] {
        let url = folder.appendingPathComponent(name)
        let target = try SCSITarget(url: url, medium: .cdROM)
        var host = try PIOHost(target: target)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        for lba in [0, 16, target.blockCount - 1] {
            let address = (0..<4).reversed().map { UInt8(truncatingIfNeeded: lba >> ($0 * 8)) }
            let actual = try host.execute([0x28, 0] + address + [0, 0, 1, 0], count: 2048)
            try file.seek(toOffset: UInt64(lba * 2048))
            #expect(actual == file.readData(ofLength: 2048))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DIAG_ROM"] != nil &&
              ProcessInfo.processInfo.environment["MACXT_SCSI_MEDIA"] != nil), arguments: [false, true])
func espTargetROMDiagnostic(disk: Bool) throws {
    let env = ProcessInfo.processInfo.environment
    let target = try SCSITarget(url: URL(fileURLWithPath: #require(env["MACXT_SCSI_MEDIA"]))
        .appendingPathComponent("user.iso"), medium: disk ? .disk : .cdROM)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: #require(env["MACXT_DIAG_ROM"]))),
                                 model: .m68040, scsiTargets: [0: target])
    var reachedDMA = false
    var completedDMA = false
    var dmaStart: UInt32 = 0
    var loggedCompletion = false
    var acceptedTypes = [UInt8]()
    var bootingDisk = false
    var noDisk = false
    var enteredRAM = false
    do {
        // Absent IDs now consume their programmed selection timeout.
        for _ in 0..<(disk ? 100_000_000 : 600_000_000) {
            let pc = machine.cpu.programCounter
            if pc == 0x0100_AF7C {
                let pointer = machine.cpu.registerSnapshot.address[0]
                let type = try machine.bus.readByte(at: pointer)
                acceptedTypes.append(type)
                print("ROM INQUIRY acceptance (disk=\(disk)): type=\(type), result=\(machine.cpu.registerSnapshot.data[0])")
            }
            if pc == 0x0100_6770 || pc == 0x0100_685A {
                let sp = machine.cpu.registerSnapshot.address[7]
                let pointer = try machine.bus.longRead(at: sp &+ 4)
                var bytes = [UInt8]()
                for offset in 0..<256 {
                    let byte = try machine.bus.readByte(at: pointer &+ UInt32(offset))
                    if byte == 0 { break }
                    bytes.append(byte)
                }
                let text = String(decoding: bytes, as: UTF8.self)
                bootingDisk = bootingDisk || text.contains("booting SCSI target")
                noDisk = noDisk || text.contains("no SCSI disk")
                print("ROM disk=\(disk) \(machine.instructions): \(text.debugDescription)")
            }
            try machine.run(instructions: 1)
            if bootingDisk && (0x0400_0000..<0x0800_0000).contains(machine.cpu.programCounter) { enteredRAM = true }
            if !reachedDMA, try machine.bus.readByte(at: 0x0201_4003) == 0x90 {
                reachedDMA = true
                dmaStart = try machine.bus.longRead(at: 0x0200_4010)
                print("DMA start next=$\(String(dmaStart, radix: 16)), limit=$\(String(try machine.bus.longRead(at: 0x0200_4014), radix: 16)), csr=$\(String(try machine.bus.longRead(at: 0x0200_0010), radix: 16)), control=$\(String(try machine.bus.readByte(at: 0x0201_4020), radix: 16))")
            }
            if reachedDMA && !loggedCompletion {
                let status = try machine.bus.readByte(at: 0x0201_4004)
                if status & 0x80 != 0 {
                    let next = try machine.bus.longRead(at: 0x0200_4010)
                    completedDMA = status & 7 == 3
                    loggedCompletion = true
                    print("DMA ESP complete next=$\(String(next, radix: 16)), status=$\(String(status, radix: 16))")
                }
            }
            if machine.cpu.isStopped || (!disk && noDisk) { break }
        }
    } catch ESP.Unsupported.command(let command) {
        print("Attached ROM stopped at \(machine.instructions), PC=$\(String(machine.cpu.programCounter, radix: 16)), ESP=$\(String(command, radix: 16))")
        Issue.record("Unexpected unsupported ESP command \(command)")
    } catch {
        Issue.record("Attached ROM stopped at \(machine.instructions), PC=$\(String(machine.cpu.programCounter, radix: 16)): \(error)")
    }
    print("ROM DMA reached=\(reachedDMA), completed=\(completedDMA), instructions=\(machine.instructions), PC=$\(String(machine.cpu.programCounter, radix: 16))")
    #expect(reachedDMA && completedDMA) // Transport progress, not successful OS boot.
    #expect(!acceptedTypes.isEmpty && acceptedTypes.allSatisfy { $0 == (disk ? 0 : 5) })
    #expect(disk ? (bootingDisk && enteredRAM && !noDisk) : (noDisk && !bootingDisk))
}