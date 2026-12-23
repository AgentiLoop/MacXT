import Foundation
import Testing
@testable import MacXTCore

/// Any image can be the SSD; of a pair that an earlier version made, either file stands for it.
@MainActor @Test func anSSDIsChosenByItsImageOrItsOldBootstrap() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let ssd = root.appendingPathComponent("ssd.img"), boot = root.appendingPathComponent("bootstrap.img"), own = root.appendingPathComponent("My disk.img")
    for file in [ssd, boot, own] { try Data([1, 2, 3, 4]).write(to: file) }
    let session = EmulatorSession(arguments: ["MacXT"])
    session.startupSSD = true
    #expect(session.ssdProblem != nil && session.startupDiskURL == nil)
    for (chosen, taken) in [(ssd, ssd), (boot, ssd), (own, own)] {
        session.selectSSDImage(chosen)
        #expect(session.ssdURL?.path == taken.path && session.startupDiskURL == session.ssdURL && session.ssdProblem == nil)
    }
    session.ssdReadOnly = true
    #expect(session.ssdProblem?.contains("writable") == true)
    session.startupSSD = false
    #expect(session.startupDiskURL == nil)
}
