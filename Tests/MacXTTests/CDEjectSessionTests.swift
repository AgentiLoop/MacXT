import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@MainActor @Test func liveCDCannotBeDetachedOrReplacedByHost() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let romURL = folder.appendingPathComponent("loop.rom")
    var rom = Data(count: 65536)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x60, 0xFE])
    try rom.write(to: romURL)
    let cd = folder.appendingPathComponent("first.iso")
    let replacement = folder.appendingPathComponent("second.iso")
    try Data(count: 4096).write(to: cd)
    try Data(count: 4096).write(to: replacement)
    let session = EmulatorSession(arguments: ["MacXT"])
    session.networkOn = false
    session.soundOn = false
    session.romURL = romURL
    session.insert(cd, in: .cdROM)
    session.start()
    try #require(session.hasMachine && session.hasCDDrive)
    session.togglePause()
    session.insert(cd, in: .cdROM)
    #expect(session.cdURL == cd)
    #expect(session.cdName == "first.iso")
    #expect(session.notice == nil)
    session.insert(nil, in: .cdROM)
    #expect(session.cdURL == cd)
    #expect(session.notice?.contains("inside the guest") == true)
    session.insert(replacement, in: .cdROM)
    #expect(session.cdURL == cd)
    session.refresh()
    #expect(session.cdURL == cd)
}

@MainActor @Test func CDCanBeRemovedBeforeMachineStarts() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iso")
    try Data(count: 4096).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let session = EmulatorSession(arguments: ["MacXT"])
    session.insert(url, in: .cdROM)
    try #require(session.cdURL == url)
    session.insert(nil, in: .cdROM)
    #expect(session.cdURL == nil && session.notice == nil)
}
