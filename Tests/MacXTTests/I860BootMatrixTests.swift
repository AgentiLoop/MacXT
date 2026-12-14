// The four-way headless check of the I860 core.
//
// Every change to a file of the I860 package has to leave all four of these booting to
// the Workspace: NeXTSTEP 3.3 and OPENSTEP 4.2, each on the MegaPixel Display alone and
// on the NeXTdimension board. The first two exercise the 68k side with the i860 absent;
// the second two put the board's i860 through its boot ROM, its kernel and the drawing
// of the Workspace, and read the text back from the board's own screen.
//
// A pass is `checkSuperChargerBoot`'s: the machine never stops, the clock chip counts
// the same seconds as the devices, and the words "File Viewer" appear on the screen the
// case is watching within the time allowed.
//
// Each case boots a copy of the disk, which it deletes afterwards, so the images in
// boot/ are never written.
//
//   I860_MATRIX=1 swift test -c release --filter i860BootMatrix
//
// I860_MATRIX_33 and I860_MATRIX_42 give the two disks (default boot/nextstep33-hd.img
// and boot/openstep42-hd.img), I860_MATRIX_ROM the cube's ROM, I860_MATRIX_EEPROM the
// NeXTdimension EEPROM, I860_MATRIX_SECONDS the device seconds allowed (default 200 on
// the MegaPixel Display, 300 with the board, which has its own ROM to get through),
// I860_MATRIX_SPEED the Super Charger setting (default 2) and I860_MATRIX_OUT a folder
// to keep the pictures in.
import Foundation
import Testing
@testable import MacXTCore

/// One of the four machines the matrix boots.
struct I860BootCase: CustomStringConvertible, Sendable {
    let system: String      // the operating system on the disk
    let board: Bool         // a NeXTdimension board as well as the MegaPixel Display
    var description: String { "\(system) \(board ? "NeXTdimension" : "MegaPixel")" }

    static let all = [
        I860BootCase(system: "3.3", board: false),
        I860BootCase(system: "3.3", board: true),
        I860BootCase(system: "4.2", board: false),
        I860BootCase(system: "4.2", board: true)
    ]
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["I860_MATRIX"] != nil),
      .serialized, arguments: I860BootCase.all)
func i860BootMatrix(_ machine: I860BootCase) throws {
    let input = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let disks = [
        "3.3": input["I860_MATRIX_33"] ?? repository.appendingPathComponent("boot/nextstep33-hd.img").path,
        "4.2": input["I860_MATRIX_42"] ?? repository.appendingPathComponent("boot/openstep42-hd.img").path
    ]
    let source = URL(fileURLWithPath: try #require(disks[machine.system]))
    let copy = FileManager.default.temporaryDirectory
        .appendingPathComponent("i860-matrix-\(machine.system)-\(machine.board ? "nd" : "mega").img")
    try? FileManager.default.removeItem(at: copy)
    try FileManager.default.copyItem(at: source, to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }

    var environment = [
        "MACXT_SC_HD": copy.path,
        "MACXT_SC_MODEL": "68040",
        "MACXT_SC_SPEED": input["I860_MATRIX_SPEED"] ?? "2",
        "MACXT_SC_SECONDS": input["I860_MATRIX_SECONDS"] ?? (machine.board ? "300" : "200"),
        "MACXT_SC_ROM": input["I860_MATRIX_ROM"] ?? home + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    ]
    if machine.board {
        environment["MACXT_SC_DIMENSION"] = input["I860_MATRIX_EEPROM"]
            ?? home + "/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin"
    }
    if let out = input["I860_MATRIX_OUT"] {
        environment["MACXT_SC_OUT"] = URL(fileURLWithPath: out)
            .appendingPathComponent("\(machine.system)-\(machine.board ? "nd" : "mega")").path
    }

    print("I860 MATRIX \(machine)")
    try checkSuperChargerBoot(environment)
    print("I860 MATRIX \(machine) PASSED")
}
