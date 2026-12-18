import Foundation
import PVBlock
import SCSITargetKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Opt-in v66 ROM diagnostic: external copyrighted assets are never bundled.
// Optional HD/SSD inputs are copied; the originals are never opened writable.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DIAG_ROM"] != nil))
func nvramROMBootDiagnostic() throws {
    let env = ProcessInfo.processInfo.environment
    let path = try #require(env["MACXT_DIAG_ROM"])
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-rom-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func copy(_ source: String, named name: String) throws -> URL {
        let destination = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: destination)
        return destination
    }
    var targets = [Int: SCSITarget]()
    if let hd = env["MACXT_DIAG_HD"] {
        targets[0] = try SCSITarget(writableDisk: copy(hd, named: "hd.img"))
    }
    let dimension = try env["MACXT_DIAG_DIMENSION"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: path)), model: .m68040,
                                  scsiTargets: targets, dimensionROM: dimension)
    if let ssd = env["MACXT_DIAG_SSD"] {
        machine.bus.pvBlock = try PVBlockDevice(url: copy(ssd, named: "root.ssd"))
    }
    var messages = [String]()
    func string(at pointer: UInt32) throws -> String {
        var bytes = [UInt8]()
        for index in 0..<512 {
            let byte = try machine.bus.readByte(at: pointer &+ UInt32(index))
            if byte == 0 { break }
            bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    for _ in 0..<100_000_000 {
        let pc = machine.cpu.programCounter
        if pc == 0x0100_6770 || pc == 0x0100_685A {
            let sp = machine.cpu.registerSnapshot.address[7]
            let format = try string(at: machine.bus.longRead(at: sp &+ 4))
            var message = format
            if format.contains("Boot command: %s") {
                message += " argument=" + (try string(at: machine.bus.longRead(at: sp &+ 8)))
            }
            if format.contains("Error code %x") {
                message += " argument=" + String(try machine.bus.longRead(at: sp &+ 8), radix: 16)
            }
            messages.append(message)
            print("ROM \(machine.instructions): \(message.debugDescription)")
            if format.contains("Boot command: %s") { break }
        }
        try machine.run(instructions: 1)
        if machine.cpu.isStopped { break }
    }
    #expect(!messages.contains { $0.contains("non-volatile memory is uninitialized") })
    #expect(!messages.contains { $0.contains("System test failed") })
    #expect(messages.contains { $0.contains("System test passed") })
    #expect(messages.contains { $0.contains("Boot command: %s") && $0.contains("argument=sd") })
    #expect(!messages.contains { $0.contains("Requesting BOOTP") })
}
