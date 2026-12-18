// The volume a machine starts from: the hard disk, the PV SSD through its patched bootstrap,
// a CD-ROM image (.iso), or the floppy disk. Previous has no such choice; MacXT's own.
//
// The ROM reads its boot device from NVRAM bytes 18 and 19 ("sd" from the cold-start RAM,
// MacXTChips/Clock CLEANROOM_SPEC.md 3.2). Only those two letters are changed: "fd" for the
// floppy disk (the ROM's `bfd`, measured with Rev 2.5 v66), "sd" otherwise. "sd" starts the
// first SCSI disk, so a CD-ROM startup puts the CD-ROM drive at SCSI ID 0 and the hard disk
// after it. The Rev 2.5 v66 ROM does not start from a CD-ROM (device type 5, "no SCSI disk");
// see DEVELOPMENT_DETAILS.md.
// From this module's CLEANROOM_SPEC.md, 2.1 and 3.1.
// Manual: none held for NeXT's ROM; what it does with these bytes is as measured ([compat]).

import Foundation

public enum StartupDisk: String, CaseIterable, Codable, Sendable, Identifiable {
    case hd, ssd, cd, floppy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hd: "HD"
        case .ssd: "SSD (PV root)"
        case .cd: "CD-ROM (.iso)"
        case .floppy: "Floppy"
        }
    }

    /// Short name for the toolbar.
    public var short: String {
        switch self {
        case .hd: "HD"
        case .ssd: "SSD"
        case .cd: "ISO"
        case .floppy: "Floppy"
        }
    }

    /// The command-line spelling: hd, ssd, cd (or iso), floppy (or fd).
    public init?(option: String) {
        switch option.lowercased() {
        case "hd": self = .hd
        case "ssd": self = .ssd
        case "cd", "iso": self = .cd
        case "floppy", "fd": self = .floppy
        default: return nil
        }
    }

    /// NVRAM bytes 18 and 19.
    public var bootDrive: String { self == .floppy ? "fd" : "sd" }

    /// SCSI IDs: the CD-ROM drive first when it is the startup disk, else after the hard disk.
    public func scsiIDs(hardDisk: Bool, cdROM: Bool) -> (hardDisk: Int?, cdROM: Int?) {
        if self == .cd, cdROM { return (hardDisk ? 1 : nil, 0) }
        return (hardDisk ? 0 : nil, cdROM ? (hardDisk ? 1 : 0) : nil)
    }
}
