import Foundation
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
