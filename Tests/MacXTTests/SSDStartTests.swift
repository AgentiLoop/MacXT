import Foundation
import PVBlock
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// The disk that is started from is one image, reached by SCSI and by the PV disk: what one writes
/// the other reads. So the guest's own check at startup looks at the disk it uses.
@MainActor @Test func theSSDIsReachedBothWays() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ssd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rom = folder.appending(path: "rom"), ssd = folder.appending(path: "ssd.img")
    try Data(count: 131_072).write(to: rom)
    try Data(count: 1 << 20).write(to: ssd)
    let line = ["MacXT", "--windowless", "--rom", rom.path, "--instructions", "1", "--no-cd-drive", "--startup", "ssd"]
    #expect(throws: Windowless.Refusal.self) { try Windowless(arguments: line) }
    #expect(throws: Windowless.Refusal.self) { try Windowless(arguments: line + ["--pv-disk", ssd.path, "--pv-read-only"]) }
    do {
        let machine = try Windowless(arguments: line + ["--pv-disk", ssd.path]).machine
        let base = PVBlockDevice.base, ram = NeXTBus.ramBase
        try machine.bus.writeLong(0x4E65_5854, at: ram)
        for (offset, value) in [(24, 7), (28, ram), (32, 512), (36, 2)] as [(UInt32, UInt32)] { try machine.bus.writeLong(value, at: base + offset) }
        #expect(try machine.bus.longRead(at: base + 40) == 0 && machine.bus.longRead(at: base + 44) == 512)
        let disk = try #require(machine.bus[scsiTarget: 0]?.currentMedia)
        #expect(disk.read(3584..<3588) == Data("NeXT".utf8))
        #expect(disk.write([1, 2, 3, 4], at: 512))
        for (offset, value) in [(24, 1), (36, 1)] as [(UInt32, UInt32)] { try machine.bus.writeLong(value, at: base + offset) }
        #expect(try machine.bus.longRead(at: ram) == 0x0102_0304)
        // Nobody else gets it meanwhile.
        #expect(throws: PVBlockDevice.Failure.self) { try PVBlockDevice(url: ssd) }
    }
    _ = try PVBlockDevice(url: ssd)
}
