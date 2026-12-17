import Foundation
import Testing
@testable import MacXTCore

@MainActor @Test func ssdPairPersistsAndRevalidates() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "MacXT.SSDPairTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? fm.removeItem(at: root)
    }
    let a = root.appendingPathComponent("a")
    let b = root.appendingPathComponent("b")
    for folder in [a, b] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["ssd.img", "bootstrap.img"] {
            try Data([1, 2, 3, 4]).write(to: folder.appendingPathComponent(name))
        }
    }
    let store = MachineStore(defaults: defaults)
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    session.selectSSDImage(a.appendingPathComponent("bootstrap.img"), bootstrap: true)
    session.startupSSD = true
    session.save(named: "Pair A")
    let savedA = try #require(store.machines.first)
    #expect(savedA.setup.ssd == a.appendingPathComponent("ssd.img").path)
    #expect(savedA.setup.ssdBootstrap == a.appendingPathComponent("bootstrap.img").path)
    #expect(savedA.setup.startupSSD == true)
    #expect(store.last == savedA)

    let reopened = EmulatorSession(store: MachineStore(defaults: defaults), arguments: ["MacXT"])
    #expect(reopened.setup == savedA.setup)
    #expect(reopened.savedName == "Pair A")
    #expect(reopened.ssdPairProblem == nil)
    #expect(!reopened.hasMachine)
    reopened.selectSSDImage(b.appendingPathComponent("ssd.img"), bootstrap: false)
    reopened.save(named: "Pair B")
    reopened.select(savedA)
    #expect(reopened.setup == savedA.setup)
    #expect(store.last == savedA)

    // Neither overwriting a named machine nor automatic remembering may save a mismatch.
    reopened.ssdBootstrapURL = b.appendingPathComponent("bootstrap.img")
    reopened.save(named: "Pair A")
    #expect(store.machines.first == savedA)
    #expect(store.last == savedA)
    #expect(reopened.notice?.contains("different folders") == true)
    reopened.select(savedA)
    reopened.ssdReadOnly = true
    reopened.save(named: "Read only")
    #expect(store.machines.count == 2)
    #expect(store.last == savedA)
    reopened.ssdReadOnly = false

    // Recheck the filesystem, rather than trusting a stored validation flag.
    try fm.removeItem(at: a.appendingPathComponent("bootstrap.img"))
    reopened.select(savedA)
    #expect(reopened.notice?.contains("SSD pair needs attention") == true)
    reopened.save(named: "Missing")
    #expect(store.machines.count == 2)
    let missingOnLaunch = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(missingOnLaunch.notice?.contains("SSD pair needs attention") == true)
    #expect(!missingOnLaunch.hasMachine)
    missingOnLaunch.romURL = root.appendingPathComponent("missing-rom")
    missingOnLaunch.start()
    #expect(missingOnLaunch.notice?.contains("Could not start") == true)
    #expect(!missingOnLaunch.checkingDisk && !missingOnLaunch.hasMachine)

    // Old records with no SSD fields remain readable, and standalone PV data disks still save.
    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(savedA)) as? [String: Any])
    var setup = try #require(legacy["setup"] as? [String: Any])
    for key in ["ssd", "ssdBootstrap", "startupSSD", "ssdReadOnly"] { setup.removeValue(forKey: key) }
    legacy["setup"] = setup
    defaults.set(legacy, forKey: "LastMachine")
    let old = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(old.ssdURL == nil && old.ssdBootstrapURL == nil && !old.startupSSD)
    old.ssdURL = b.appendingPathComponent("ssd.img")
    old.ssdReadOnly = true
    old.save(named: "PV data")
    #expect(store.machines.last?.name == "PV data")
    #expect(store.last?.setup.ssdReadOnly == true)
}
