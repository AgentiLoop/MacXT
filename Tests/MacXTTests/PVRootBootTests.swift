import Foundation
import PVBlock
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore
@testable import MacXTMachine

/// Requires a patched HD bootstrap and its matching PV root image; never opens the sources writable.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PV_ROOT_HD"] != nil))
func pvRootBootWithNetwork() throws {
    let env = ProcessInfo.processInfo.environment
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-pv-root-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let hd = folder.appendingPathComponent("bootstrap.img")
    let ssd = folder.appendingPathComponent("root.img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(env["MACXT_PV_ROOT_HD"])), to: hd)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(env["MACXT_PV_ROOT_SSD"])), to: ssd)
    var target = try SCSITarget(writableDisk: hd)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_PV_ROOT_ROM"]))),
                                  model: .m68040, scsiTargets: [0: target], floppyDrive: true)
    let pv = try PVBlockDevice(url: ssd)
    machine.bus.pvBlock = pv
    let network = UserNetwork()
    machine.bus.network = network
    defer { network.stop() }
    let emulator = Emulator(machine: machine, hideStartupVideo: true)
    let start = ProcessInfo.processInfo.systemUptime
    emulator.start()
    Thread.sleep(forTimeInterval: 60)
    emulator.stop()
    let snapshot = emulator.latest()
    #expect(snapshot.failure == nil)
    let text = try guestScreenText(machine, savingTo: env["MACXT_PV_ROOT_OUT"])
    print("PV ROOT: " + text.joined(separator: " | "))
    print("PV ROOT elapsed \(ProcessInfo.processInfo.systemUptime - start)s, read \(pv.readBytes) bytes, written \(pv.writeBytes) bytes, flushes \(pv.flushes)")
    #expect(text.contains { $0.contains("File Viewer") })
    #expect(pv.readBytes > 0 && pv.writeBytes > 0 && pv.flushes > 0)
}
