// The four-way headless check of the i860Xp core.
//
// Every change to a file of the i860Xp package has to leave all four of these booting to
// the Workspace: NeXTSTEP 3.3 and OPENSTEP 4.2, each on the MegaPixel Display alone and
// on the NeXTdimension board. The first two exercise the 68k side with the i860 absent;
// the second two put the board's i860 through its boot ROM, its kernel and the drawing
// of the Workspace, and read the text back from the board's own screen.
//
// A pass is `checkDiskBoot`'s: the machine never stops, the clock chip counts
// the same seconds as the devices, and the words "File Viewer" appear on the screen the
// case is watching within the time allowed.
//
// Each case boots a copy of the disk, which it deletes afterwards, so the images in
// boot/ are never written.
//
//   i860Xp_MATRIX=1 swift test -c release --filter i860BootMatrix
//
// i860Xp_MATRIX_33 and i860Xp_MATRIX_42 give the two disks (default boot/nextstep33-hd.img
// and boot/openstep42-hd.img), i860Xp_MATRIX_ROM the cube's ROM, i860Xp_MATRIX_EEPROM the
// NeXTdimension EEPROM, i860Xp_MATRIX_SECONDS the device seconds allowed (default 200 on
// the MegaPixel Display, 300 with the board, which has its own ROM to get through),
// and i860Xp_MATRIX_OUT a folder to keep the pictures in.
import Foundation
import Testing

/// One of the four machines the matrix boots.
struct i860XpBootCase: CustomStringConvertible, Sendable {
    let system: String      // the operating system on the disk
    let board: Bool         // a NeXTdimension board as well as the MegaPixel Display
    var description: String { "\(system) \(board ? "NeXTdimension" : "MegaPixel")" }

    static let all = [
        i860XpBootCase(system: "3.3", board: false),
        i860XpBootCase(system: "3.3", board: true),
        i860XpBootCase(system: "4.2", board: false),
        i860XpBootCase(system: "4.2", board: true)
    ]
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["i860Xp_MATRIX"] != nil),
      .serialized, arguments: i860XpBootCase.all)
func i860BootMatrix(_ machine: i860XpBootCase) throws {
    let input = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let disks = [
        "3.3": input["i860Xp_MATRIX_33"] ?? repository.appendingPathComponent("boot/nextstep33-hd.img").path,
        "4.2": input["i860Xp_MATRIX_42"] ?? repository.appendingPathComponent("boot/openstep42-hd.img").path
    ]
    let source = URL(fileURLWithPath: try #require(disks[machine.system]))
    let copy = FileManager.default.temporaryDirectory
        .appendingPathComponent("i860-matrix-\(machine.system)-\(machine.board ? "nd" : "mega").img")
    try? FileManager.default.removeItem(at: copy)
    try FileManager.default.copyItem(at: source, to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }

    var environment = [
        "MACXT_BOOT_HD": copy.path,
        "MACXT_BOOT_MODEL": "68040",
        "MACXT_BOOT_SECONDS": input["i860Xp_MATRIX_SECONDS"] ?? (machine.board ? "300" : "200"),
        "MACXT_BOOT_ROM": input["i860Xp_MATRIX_ROM"] ?? home + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    ]
    if machine.board {
        environment["MACXT_BOOT_DIMENSION"] = input["i860Xp_MATRIX_EEPROM"]
            ?? home + "/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin"
    }
    if let out = input["i860Xp_MATRIX_OUT"] {
        environment["MACXT_BOOT_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("\(machine.system)-\(machine.board ? "nd" : "mega")").path
    }

    print("i860Xp MATRIX \(machine)")
    try checkDiskBoot(environment)
    print("i860Xp MATRIX \(machine) PASSED")
}
