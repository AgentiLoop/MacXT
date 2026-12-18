import Foundation
import GuestPatches
import PVBlock
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore
@testable import MacXTMachine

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
    var failed = false
    // The machine and PV device live only in this scope, so the image lock is released
    // before the on-disk kernel is checked below.
    try {
        // One file, two views: raw devices (fsck, labels) use SCSI, the block device uses PV.
        // The standard backend is uncached, so each sees the other's writes.
        var target = try SCSITarget(writableDisk: disk)
        target.clockTime = Int(Date().timeIntervalSince1970)
        let machine = try NeXTMachine(rom: rom, model: .m68040, machine: .init(color: false, turbo: true),
                                      scsiTargets: [0: target], floppyDrive: true)
        let pv = try PVBlockDevice(url: disk, locking: false)
        machine.bus.pvBlock = pv
        if env["MACXT_RUNTIME_SSD_CONTROL"] == nil { machine.ssdKernelPatch = try SSDKernelPatch(kernel: original) }
        machine.bus.verboseBoot = verbose
        let network = UserNetwork()
        machine.bus.network = network
        machine.bus.networkSpeed = 1000
        defer { network.stop() }
        var lastText = ""
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline && machine.instructions < 2_000_000_000 {
            do { try machine.run(instructions: 5_000_000, skippingIdle: true) } catch {
                print("RUNTIME SSD stopped: \(error) PC \(String(machine.cpu.programCounter, radix: 16)) TC \(String(machine.cpu.m68040.translationControlRegister, radix: 16))")
                // Report kernel text that differs from the file (the donor is expected to).
                let textEnd = 0xA0000
                var changed: [String] = []
                var index = 0x2000
                while index < textEnd, changed.count < 12 {
                    if machine.bus.ram[index] != original[index] {
                        let start = index
                        while index < textEnd, machine.bus.ram[index] != original[index] { index += 1 }
                        changed.append("\(String(start + Int(NeXTBus.ramBase), radix: 16))+\(index - start)")
                    }
                    index += 1
                }
                print("RUNTIME SSD changed text: \(changed)")
                let pcAt = Int(machine.cpu.programCounter) - Int(NeXTBus.ramBase)
                if pcAt >= 64, pcAt + 64 < original.count {
                    let span = pcAt - 64..<pcAt + 64
                    print("RUNTIME SSD ram  \(machine.bus.ram[span].map { String(format: "%02x", $0) }.joined())")
                    print("RUNTIME SSD file \(original[span].map { String(format: "%02x", $0) }.joined())")
                }
                failed = true
                break
            }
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
            if text != lastText {
                print("RUNTIME SSD \(verbose ? "verbose" : "graphical") \(machine.instructions): \(text)")
                lastText = text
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
        let probe = 0x1AA08..<0x1AA88
        if let dump = env["MACXT_RUNTIME_SSD_DUMP"] { try Data(machine.bus.ram[0..<0xC0000]).write(to: URL(fileURLWithPath: dump)) }
        print("RUNTIME SSD end TC \(String(machine.cpu.m68040.translationControlRegister, radix: 16)) text@401aa08 intact=\(machine.bus.ram[probe].elementsEqual(original[probe])) d1e0 intact=\(machine.bus.ram[0xd1e0..<0xd260].elementsEqual(original[0xd1e0..<0xd260]))")
        (readBytes, writeBytes) = (pv.readBytes, pv.writeBytes)
        try machine.reset()
        resetCleared = machine.ssdKernelPatch?.installed == false
        machine.bus.pvBlock = nil
    }()
    let unchanged = try kernel() == original
    print("RUNTIME SSD result installed=\(reportedPatch) desktop=\(desktopSamples) panic=\(panicked) read=\(readBytes) write=\(writeBytes) kernelUnchanged=\(unchanged)")
    #expect(reportedPatch)
    #expect(!failed)
    #expect(!panicked)
    #expect(desktopSamples >= 3)
    #expect(readBytes > 0 && writeBytes > 0)
    #expect(resetCleared)
    #expect(unchanged, "The on-disk kernel changed")
}
