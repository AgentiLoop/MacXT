import Foundation
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore

@Test func ssdKernelPatchRejectsUnknownKernel() {
    #expect(throws: (any Error).self) { _ = try SSDKernelPatch(kernel: Data(repeating: 0, count: 4096)) }
}

/// One disposable image: its unmodified kernel loads through SCSI; root I/O uses PV.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RUNTIME_SSD_HD"] != nil))
func ssdKernelPatchRealBoot() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_RUNTIME_SSD_HD"]))
    let helper = URL(fileURLWithPath: try #require(env["MACXT_RUNTIME_SSD_HELPER"]))
    let rom = try Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_RUNTIME_SSD_ROM"])))
    let verbose = env["MACXT_RUNTIME_SSD_GRAPHICAL"] == nil
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-runtime-ssd-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let disk = folder.appendingPathComponent("disk.img")
    try FileManager.default.copyItem(at: source, to: disk)
    func kernel() throws -> Data {
        let output = folder.appendingPathComponent("kernel")
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = helper
        process.arguments = ["browse", "--raw", disk.path, "/sdmach"]
        process.standardOutput = handle
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return try Data(contentsOf: output)
    }
    let original = try kernel()
    func word(_ offset: Int) -> Int {
        original[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }
    var at = 28
    var panicAddress: Int?
    for _ in 0..<word(16) {
        if word(at) == 2 {
            for i in 0..<word(at + 12) {
                let record = word(at + 8) + i * 12
                let start = word(at + 16) + word(record)
                if String(decoding: original[start...].prefix { $0 != 0 }, as: UTF8.self) == "_panicstr" {
                    panicAddress = word(record + 8)
                }
            }
        }
        at += word(at + 4)
    }
    let panicOffset = try #require(panicAddress) - Int(NeXTBus.ramBase)
    var reportedPatch = false
    var desktopSamples = 0
    var panicked = false
    var readBytes: UInt64 = 0, writeBytes: UInt64 = 0
    var resetCleared = false
    // The machine and PV device live only in this scope, so the image lock is released
    // before the on-disk kernel is checked below.
    try {
        // The SCSI view is an immutable loading snapshot, not another bootstrap file.
        var target = try SCSITarget(url: disk, medium: .disk)
        target.clockTime = Int(Date().timeIntervalSince1970)
        let machine = try NeXTMachine(rom: rom, model: .m68040, machine: .init(color: false, turbo: true),
                                      scsiTargets: [0: target], floppyDrive: true)
        let pv = try PVBlockDevice(url: disk)
        machine.bus.pvBlock = pv
        machine.ssdKernelPatch = try SSDKernelPatch(kernel: original)
        machine.bus.verboseBoot = verbose
        machine.bootROMAtNormalSpeed = true
        let network = UserNetwork()
        machine.bus.network = network
        machine.bus.networkSpeed = 1000
        defer { network.stop() }
        var previous = ""
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline && machine.instructions < 2_000_000_000 {
            try machine.run(instructions: 5_000_000, skippingIdle: true)
            if machine.ssdKernelPatch?.installed == true {
                if !reportedPatch {
                    print("RUNTIME SSD installed at \(machine.instructions) instructions")
                    reportedPatch = true
                }
                let panic = machine.bus.ram[panicOffset..<panicOffset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                if panic != 0 {
                    print("RUNTIME SSD panicstr=\(String(panic, radix: 16))")
                    panicked = true
                }
            }
            let text = try guestScreenText(machine).joined(separator: " | ")
            if text != previous {
                print("RUNTIME SSD \(verbose ? "verbose" : "graphical") \(machine.instructions): \(text)")
                previous = text
            }
            if text.lowercased().contains("panic") { panicked = true }
            if machine.instructions % 100_000_000 == 0 {
                print("RUNTIME SSD PC \(String(machine.cpu.programCounter, radix: 16)) read \(pv.readBytes) write \(pv.writeBytes)")
            }
            if panicked { break }
            desktopSamples = text.contains("File Viewer") ? desktopSamples + 1 : 0
            if desktopSamples >= 3 { break }
        }
        if let output = env["MACXT_RUNTIME_SSD_OUT"] { _ = try guestScreenText(machine, savingTo: output) }
        (readBytes, writeBytes) = (pv.readBytes, pv.writeBytes)
        try machine.reset()
        resetCleared = machine.ssdKernelPatch?.installed == false
        machine.bus.pvBlock = nil
    }()
    let unchanged = try kernel() == original
    print("RUNTIME SSD result installed=\(reportedPatch) desktop=\(desktopSamples) panic=\(panicked) read=\(readBytes) write=\(writeBytes) kernelUnchanged=\(unchanged)")
    #expect(reportedPatch)
    #expect(!panicked)
    #expect(desktopSamples >= 3)
    #expect(readBytes > 0 && writeBytes > 0)
    #expect(resetCleared)
    #expect(unchanged, "The on-disk kernel changed")
}
