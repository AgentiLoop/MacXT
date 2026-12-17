import Foundation
import Testing
@testable import MacXTCore

@MainActor @Test func ssdPairSelectionAndValidation() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let a = root.appendingPathComponent("a")
    let b = root.appendingPathComponent("b")
    for folder in [a, b] {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["ssd.img", "bootstrap.img"] {
            try Data([1, 2, 3, 4]).write(to: folder.appendingPathComponent(name))
        }
    }
    let session = EmulatorSession(arguments: ["MacXT"])
    for bootstrap in [false, true] {
        for name in ["ssd.img", "bootstrap.img"] {
            session.selectSSDImage(a.appendingPathComponent(name), bootstrap: bootstrap)
            #expect(session.ssdURL == a.appendingPathComponent("ssd.img"))
            #expect(session.ssdBootstrapURL == a.appendingPathComponent("bootstrap.img"))
            #expect(session.ssdPairProblem == nil)
        }
    }
    session.ssdBootstrapURL = b.appendingPathComponent("bootstrap.img")
    #expect(session.ssdPairProblem?.contains("different folders") == true)
    session.startupSSD = true
    session.romURL = root.appendingPathComponent("missing-rom")
    session.start()
    #expect(session.notice?.contains("different folders") == true)
    #expect(!session.checkingDisk && !session.hasMachine)
    session.selectSSDImage(b.appendingPathComponent("bootstrap.img"), bootstrap: true)
    #expect(session.ssdURL == b.appendingPathComponent("ssd.img"))
    session.ssdURL = session.ssdBootstrapURL
    #expect(session.ssdPairProblem?.contains("separate files") == true)
    session.ssdURL = b.appendingPathComponent("bootstrap.img")
    session.ssdBootstrapURL = b.appendingPathComponent("ssd.img")
    #expect(session.ssdPairProblem?.contains("reversed") == true)
    session.selectSSDImage(a.appendingPathComponent("ssd.img"), bootstrap: false)
    session.ssdReadOnly = true
    #expect(session.ssdPairProblem?.contains("writable") == true)
    session.ssdReadOnly = false
    try fm.removeItem(at: a.appendingPathComponent("bootstrap.img"))
    session.selectSSDImage(a.appendingPathComponent("ssd.img"), bootstrap: false)
    #expect(session.ssdBootstrapURL == nil)
    #expect(session.ssdPairProblem != nil)
    try fm.linkItem(at: a.appendingPathComponent("ssd.img"), to: a.appendingPathComponent("bootstrap.img"))
    session.selectSSDImage(a.appendingPathComponent("ssd.img"), bootstrap: false)
    #expect(session.ssdPairProblem?.contains("hard links") == true)
    try fm.removeItem(at: a.appendingPathComponent("bootstrap.img"))
    try fm.createSymbolicLink(at: a.appendingPathComponent("bootstrap.img"), withDestinationURL: a.appendingPathComponent("ssd.img"))
    #expect(session.ssdPairProblem?.contains("separate files") == true)
    try fm.removeItem(at: a.appendingPathComponent("bootstrap.img"))
    try Data().write(to: a.appendingPathComponent("bootstrap.img"))
    #expect(session.ssdPairProblem?.contains("nonempty") == true)
    try fm.removeItem(at: a.appendingPathComponent("bootstrap.img"))
    try fm.createDirectory(at: a.appendingPathComponent("bootstrap.img"), withIntermediateDirectories: false)
    #expect(session.ssdPairProblem?.contains("regular") == true)
}
