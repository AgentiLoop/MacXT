import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PV_GUEST"] != nil))
@MainActor func pvBlockNativeGuest() throws {
    let env = ProcessInfo.processInfo.environment
    let root = try #require(env["MACXT_PV_GUEST"])
    let run = try Windowless(arguments: ["--windowless", "--rom", "roms/68040/Rev_2.5_v66.BIN",
        "--hd", root + "/dev.img", "--cd", NSHomeDirectory() + "/Downloads/NeXTSTEP33/developer.iso",
        "--pv-disk", root + "/data.img", "--instructions", "1500000000"])
    _ = run.run()
    let ram = run.machine.bus.ram
    for base in [0x1FFE100, 0x3FFE100, 0x7FFE100] where base + 0x100C <= ram.count {
        if ram[base..<base + 4].elementsEqual([0, 6, 0x30, 0x61]) {
            print("PV GUEST LOG: " + String(decoding: ram[base + 12..<base + 0x100C].filter { $0 != 0 }, as: UTF8.self))
        }
    }
    let disk = try #require(run.machine.bus.pvBlock)
    print("PV DMA read=\(disk.readBytes) write=\(disk.writeBytes) flush=\(disk.flushes)")
}
