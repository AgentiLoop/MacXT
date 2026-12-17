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

@Test func pairNeedsBothFiles() {
    #expect(SSDPair.problem(ssd: nil, bootstrap: nil, readOnly: false)?.contains("together") == true)
}

@Test func bootCommandFitsTheNVRAMField() {
    #expect(BootCommand.problem("sd -s") == nil)
    #expect(BootCommand.problem("sd abcdefgh") == nil)
    #expect(BootCommand.problem("sd abcdefghi") != nil)
    #expect(BootCommand.problem("sd\u{e9}") != nil)
    #expect(BootCommand.problem("") == nil)
}
