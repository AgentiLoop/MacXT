import EmulatorMedia
import Foundation
import SCSITargetKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@MainActor @Test func solidStateSelectionPersistsAndOldSetupsDefaultOff() throws {
    let domain = "MacXT-SSD-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.ssdURL == nil && !session.ssdReadOnly)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let hd = folder.appendingPathComponent("hd.img")
    let ssd = folder.appendingPathComponent("ssd.img")
    session.hardDiskURL = hd
    session.ssdURL = ssd
    session.ssdReadOnly = true
    session.save(named: "SSD")
    let reopened = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(reopened.hardDiskURL == hd && reopened.ssdURL == ssd && reopened.ssdReadOnly)
    #expect(reopened.setup.ssd == ssd.path && reopened.setup.ssdReadOnly == true)
    reopened.setup = MachineSetup()
    #expect(reopened.ssdURL == nil && !reopened.ssdReadOnly)
    reopened.select(try #require(reopened.machines.first))
    #expect(reopened.hardDiskURL == hd && reopened.ssdURL == ssd)
    let remembered = store.last
    let bootstrap = folder.appendingPathComponent("bootstrap.img")
    session.ssdReadOnly = false
    let beforeInvalidPair = store.last
    session.ssdBootstrapURL = bootstrap
    session.startupSSD = true
    #expect(session.ssdPairProblem != nil)
    #expect(store.last == beforeInvalidPair)
    let rejected = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(!rejected.startupSSD && rejected.ssdBootstrapURL == nil)
    for image in [ssd, bootstrap] {
        try Data([1, 2, 3, 4]).write(to: image)
    }
    try #require(session.ssdPairProblem == nil)
    session.save(named: "SSD")
    let selected = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(selected.startupSSD && selected.startupDiskURL == bootstrap)
    selected.startupSSD = false
    #expect(selected.startupDiskURL == hd && selected.ssdURL == ssd)
    selected.startupSSD = true
    #expect(selected.startupDiskURL == bootstrap && selected.hardDiskURL == hd)
    let explicit = EmulatorSession(arguments: ["MacXT", "--startup", "ssd", "--ssd-bootstrap", bootstrap.path, "--pv-disk", ssd.path, "--hd", hd.path])
    #expect(explicit.startupSSD && explicit.startupDiskURL == bootstrap && explicit.hardDiskURL == hd)
    let invalid = EmulatorSession(arguments: ["MacXT", "--startup", "invalid"])
    #expect(invalid.notice == "--startup requires hd, ssd, cd (or iso) or floppy")
    store.last = remembered
    let cli = EmulatorSession(store: store, arguments: ["MacXT", "--pv-disk", ssd.path, "--hd", hd.path, "--pv-read-only"])
    #expect(cli.ssdURL == ssd && cli.hardDiskURL == hd && cli.ssdReadOnly)
    #expect(store.last == remembered)
    let old = try JSONEncoder().encode(MachineSetup(solidStateDisk: true))
    let legacy = try JSONDecoder().decode(MachineSetup.self, from: old)
    reopened.setup = legacy
    #expect(reopened.ssdURL == nil && !reopened.ssdReadOnly)
    #expect(reopened.setup.solidStateDisk == nil)
    let removed = EmulatorSession(arguments: ["MacXT", "--ssd"])
    #expect(removed.notice?.contains("image caching has been removed") == true && !removed.hasMachine)
    let missing = EmulatorSession(arguments: ["MacXT", "--pv-disk"])
    #expect(missing.notice == "--pv-disk requires a path")
}

@Test func solidStateSCSICommandsAndWritesMatchStandard() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let a = folder.appendingPathComponent("standard.img"), b = folder.appendingPathComponent("ssd.img")
    let bytes = Data((0..<262144).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 9)) })
    try bytes.write(to: a)
    try bytes.write(to: b)
    var standard = try SCSITarget(writableDisk: a)
    var ssd = try SCSITarget(writableDisk: b, backend: .solidState)
    let commands: [[UInt8]] = [
        [0x12, 0, 0, 0, 36, 0], [0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        [0x1A, 0, 0x3F, 0, 255, 0], [0x08, 0, 0, 0, 0, 0],
        [0x28, 0, 0, 0, 0, 127, 0, 0, 4, 0],
        [0x28, 0, 0, 0, 2, 0, 0, 0, 1, 0], [0x03, 0, 0, 0, 18, 0]
    ]
    for command in commands {
        let expected = standard.execute(command), actual = ssd.execute(command)
        #expect(actual.status == expected.status && actual.data == expected.data && actual.dataOut == expected.dataOut)
    }
    let write: [UInt8] = [0x2A, 0, 0, 0, 0, 127, 0, 0, 4, 0]
    #expect(standard.execute(write).dataOut == 2048)
    #expect(ssd.execute(write).dataOut == 2048)
    for value in UInt8(1)...4 {
        let block = [UInt8](repeating: value, count: 512)
        #expect(standard.write(block) && ssd.write(block))
    }
    let read: [UInt8] = [0x28, 0, 0, 0, 0, 127, 0, 0, 4, 0]
    #expect(standard.execute(read).data == ssd.execute(read).data)
    #expect(try Data(contentsOf: a) == Data(contentsOf: b))
}

/// Runs on temporary copies only. Both backends must reach File Viewer.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SSD_BOOT_HD"] != nil))
func solidStateRealBootComparison() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_SSD_BOOT_HD"]))
    let rom = try Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_SSD_BOOT_ROM"])))
    for backend in [Media.Backend.standard, .solidState] {
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-ssd-\(UUID().uuidString).img")
        try FileManager.default.copyItem(at: source, to: disk)
        defer { try? FileManager.default.removeItem(at: disk) }
        var target = try SCSITarget(writableDisk: disk, backend: backend)
        target.clockTime = Int(Date().timeIntervalSince1970)
        let machine = try NeXTMachine(rom: rom, model: .m68040, scsiTargets: [0: target], floppyDrive: true)
        let start = ProcessInfo.processInfo.systemUptime
        var desktop = false
        for _ in 0..<120 {
            try machine.run(instructions: 5_000_000)
            let text = try guestScreenText(machine)
            if text.contains(where: { $0.contains("File Viewer") }) {
                print("SSD boot \(source.lastPathComponent) \(backend): File Viewer after \(ProcessInfo.processInfo.systemUptime - start) seconds, \(machine.instructions) instructions")
                desktop = true
                break
            }
            if ProcessInfo.processInfo.systemUptime - start > 240 { break }
        }
        #expect(desktop, "\(backend) did not reach File Viewer")
    }
}
