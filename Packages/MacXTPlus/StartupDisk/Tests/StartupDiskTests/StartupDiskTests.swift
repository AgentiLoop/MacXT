import Foundation
import Testing
@testable import StartupDisk

@Test func floppyStartsWithFdAndTheRestWithSd() {
    #expect(StartupDisk.floppy.bootDrive == "fd")
    for disk in [StartupDisk.hd, .ssd, .cd] { #expect(disk.bootDrive == "sd") }
}

@Test func cdStartupPutsTheDriveFirst() {
    #expect(StartupDisk.cd.scsiIDs(hardDisk: true, cdROM: true) == (1, 0))
    #expect(StartupDisk.cd.scsiIDs(hardDisk: false, cdROM: true) == (nil, 0))
    #expect(StartupDisk.hd.scsiIDs(hardDisk: true, cdROM: true) == (0, 1))
    #expect(StartupDisk.floppy.scsiIDs(hardDisk: false, cdROM: true) == (nil, 0))
    #expect(StartupDisk.ssd.scsiIDs(hardDisk: true, cdROM: false) == (0, nil))
}

@Test func optionSpellings() {
    #expect(StartupDisk(option: "ISO") == .cd)
    #expect(StartupDisk(option: "cd") == .cd)
    #expect(StartupDisk(option: "fd") == .floppy)
    #expect(StartupDisk(option: "floppy") == .floppy)
    #expect(StartupDisk(option: "ssd") == .ssd)
    #expect(StartupDisk(option: "hd") == .hd)
    #expect(StartupDisk(option: "tape") == nil)
}

@Test func anSSDIsCheckedBeforeAStart() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), ssd = folder.appending(path: "ssd.img")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(SSDStart.problem(ssd: nil, readOnly: false)?.contains("needs an SSD") == true)
    #expect(SSDStart.problem(ssd: ssd, readOnly: false)?.contains("Could not read") == true)
    #expect(SSDStart.problem(ssd: folder, readOnly: false)?.contains("regular") == true)
    try Data().write(to: ssd)
    #expect(SSDStart.problem(ssd: ssd, readOnly: false)?.contains("nonempty") == true)
    try Data([1]).write(to: ssd)
    #expect(SSDStart.problem(ssd: ssd, readOnly: false) == nil)
    #expect(SSDStart.problem(ssd: ssd, readOnly: true)?.contains("writable") == true)
    // A pair of an earlier version: either file stands for the SSD.
    let bootstrap = folder.appending(path: "bootstrap.img"), other = folder.appending(path: "other.img")
    #expect(SSDStart.image(for: bootstrap).path == ssd.path && SSDStart.image(for: other) == other)
    try FileManager.default.removeItem(at: ssd)
    #expect(SSDStart.image(for: bootstrap) == bootstrap)
}

@Test func bootCommandFitsTheNVRAMField() {
    #expect(BootCommand.problem("sd -s") == nil)
    #expect(BootCommand.problem("sd abcdefgh") == nil)
    #expect(BootCommand.problem("sd abcdefghi") != nil)
    #expect(BootCommand.problem("sd\u{e9}") != nil)
    #expect(BootCommand.problem("") == nil)
}
