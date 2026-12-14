import SCSITargetKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import Vision
@testable import MacXTCore

/// Text recognised on the guest screen, top line first.
func guestScreenText(_ machine: NeXTMachine, savingTo path: String? = nil) throws -> [String] {
    let provider = try #require(CGDataProvider(data: Data(machine.bus.rgbaFrame()) as CFData))
    let image = try #require(CGImage(
        width: machine.bus.screen.width, height: machine.bus.screen.height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: machine.bus.screen.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    if let path, let file = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        .compactMap { $0.topCandidates(1).first?.string }
}

/// The kernel's message buffer: NeXTSTEP 3.3 keeps it at $07FFE100 with 64 MiB of RAM,
/// a header long $00063061 followed by two indices and the text.
func guestKernelLog(_ machine: NeXTMachine) -> String {
    let ram = machine.bus.ram
    guard ram[0x3FF_E100..<0x3FF_E104].elementsEqual([0x00, 0x06, 0x30, 0x61]) else { return "" }
    return String(decoding: ram[0x3FF_E10C..<0x3FF_F10C].prefix { $0 != 0 }, as: UTF8.self)
}

/// Runs a machine for the installer tests: advances it, watches the screen and types.
private final class GuestDriver {
    let machine: NeXTMachine
    private(set) var failure: String?

    /// Keep the destination at SCSI ID 0, as it will be when booted alone. The v66
    /// monitor is told explicitly to boot the read-only installation disk at ID 1.
    init(rom: String, media: String, hardDisk: URL, speed: MachineSpeed = .normal) throws {
        let source = try SCSITarget(url: URL(fileURLWithPath: media).appendingPathComponent("user.iso"), medium: .disk)
        machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  scsiTargets: [0: SCSITarget(writableDisk: hardDisk), 1: source], speed: speed)
    }

    // Counts are normal-speed instruction budgets; scaling keeps device time, including
    // the key holds below, equal at every Super Charger setting.
    func advance(_ count: Int) {
        let end = machine.instructions + count * machine.bus.speed.rawValue
        while machine.instructions < end, failure == nil {
            let before = machine.instructions
            do { try machine.run(instructions: min(1000, end - machine.instructions)) } catch { failure = "\(error)" }
            if machine.instructions == before && failure == nil { failure = "CPU stopped" }
        }
    }

    /// Looks at the screen every 3.2 device seconds until `text` is on it.
    func reaches(_ text: String, within limit: Int) throws -> Bool {
        let end = machine.instructions + limit * machine.bus.speed.rawValue
        while machine.instructions < end, failure == nil {
            advance(min(20_000_000, (end - machine.instructions) / machine.bus.speed.rawValue))
            if try guestScreenText(machine).contains(where: { $0.contains(text) }) { return true }
        }
        return false
    }

    /// Types one line. Each key is held for 80 ms of guest time and left up for as long.
    func enter(_ keycodes: UInt8...) throws {
        for keycode in keycodes + [0x2A] {
            try machine.bus.key(keycode, down: true)
            advance(500_000)
            try machine.bus.key(keycode, down: false)
            advance(500_000)
        }
    }

    /// Answers the installer's questions up to "Ready to install NEXTSTEP" on the hard
    /// disk at target 0. Key $4A is "1" and $4B is "2".
    func chooseHardDisk() throws {
        try #require(try reaches("NeXT>", within: 400_000_000))
        // bsd(1,0,0)sdmach rootdev=sd1: both loader and kernel use the installation disk.
        for (key, modifiers): (UInt8, UInt8) in [
            (0x35, 0), (0x3A, 0), (0x3B, 0), (0x1F, 0x02), (0x4A, 0),
            (0x2E, 0), (0x20, 0), (0x2E, 0), (0x20, 0), (0x20, 0x02),
            (0x3A, 0), (0x3B, 0), (0x36, 0), (0x39, 0), (0x33, 0), (0x40, 0),
            (0x38, 0), (0x45, 0), (0x07, 0), (0x07, 0), (0x48, 0), (0x3B, 0),
            (0x44, 0), (0x34, 0), (0x1C, 0), (0x3A, 0), (0x3B, 0), (0x4A, 0), (0x2A, 0),
        ] {
            try machine.bus.key(key, modifiers: modifiers, down: true)
            advance(500_000)
            try machine.bus.key(key, modifiers: modifiers, down: false)
            advance(500_000)
        }
        try #require(try reaches("Type 1 to use the English language", within: 400_000_000))
        let log = guestKernelLog(machine)
        #expect(log.contains("root on sd1") && !log.contains("errno"))
        #expect(log.contains("MacXT   HARD DISK Rev 0001 as sd0 at sc0 target 0 lun 0"))
        // English, then explicitly choose the first disk rather than the startup medium.
        try enter(0x4A)
        try #require(try reaches("Type 1 to install NEXTSTEP on this disk", within: 100_000_000))
        try enter(0x4B)
        try #require(try reaches("Type the number for the disk on which you want to install", within: 100_000_000))
        try enter(0x4A)
        try #require(try reaches("Ready to install NEXTSTEP", within: 100_000_000))
    }

    func report(_ label: String, screen path: String?) {
        print("\(label): \(machine.instructions) instructions, PC=$\(String(machine.cpu.programCounter, radix: 16)), failure=\(failure ?? "none")")
        let screen = (try? guestScreenText(machine, savingTo: path)) ?? []
        print("---- kernel log ----\n\(guestKernelLog(machine))---- screen ----\n\(screen.joined(separator: "\n"))")
    }
}

/// Creates an empty (sparse) hard disk image of `megabytes` at `url`, which must not exist.
private func createHardDisk(at url: URL, megabytes: Int) throws {
    try #require(FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil)
                 && (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) == 0)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(megabytes) * 1024 * 1024)
    try handle.close()
}

/// Opt-in: boots the supplied v66 ROM from the NeXTSTEP 3.3 user.iso attached as a disk,
/// with an empty temporary hard disk beside it, and answers the installer's questions by
/// key presses up to its last confirmation. Run it in a release build
/// (`swift test -c release -Xswiftc -enable-testing`); a debug build takes many minutes.
/// MACXT_BOOT_SCREEN names a PNG base path; each speed gets its own suffix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_DIAG"] != nil), arguments: MachineSpeed.allCases)
func installerWalkthrough(speed: MachineSpeed) throws {
    let env = ProcessInfo.processInfo.environment
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-\(UUID().uuidString).img")
    try createHardDisk(at: disk, megabytes: 1024)
    defer { try? FileManager.default.removeItem(at: disk) }
    let guest = try GuestDriver(rom: #require(env["MACXT_DIAG_ROM"]), media: #require(env["MACXT_SCSI_MEDIA"]), hardDisk: disk, speed: speed)
    defer { guest.report("Installer walkthrough \(speed.rawValue)x", screen: env["MACXT_BOOT_SCREEN"].map { "\($0)-\(speed.rawValue)x.png" }) }
    try guest.chooseHardDisk()
    #expect(guest.failure == nil)
}

/// Opt-in: the same walkthrough, then the installation itself. MACXT_INSTALL_DISK names
/// the 1 GiB hard disk image to create; the file must not exist yet and is kept. The
/// installer copies the essential system onto it (about 300 MB written, 1.65 billion
/// normal-speed instructions) and asks for a restart from the hard disk, where this ends.
/// MACXT_INSTALL_SPEED selects 1 (default), 2 or 4; input and timeouts use device time.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_INSTALL_DISK"] != nil))
func installsEssentialsOntoHardDisk() throws {
    let env = ProcessInfo.processInfo.environment
    let speed = try #require(MachineSpeed(rawValue: Int(env["MACXT_INSTALL_SPEED"] ?? "1") ?? 0))
    let disk = URL(fileURLWithPath: try #require(env["MACXT_INSTALL_DISK"]))
    try #require(!FileManager.default.fileExists(atPath: disk.path), "MACXT_INSTALL_DISK must not exist yet")
    try createHardDisk(at: disk, megabytes: 1024)
    let guest = try GuestDriver(rom: #require(env["MACXT_DIAG_ROM"]), media: #require(env["MACXT_SCSI_MEDIA"]), hardDisk: disk, speed: speed)
    defer { guest.report("Installation \(speed.rawValue)x", screen: env["MACXT_BOOT_SCREEN"]) }
    try guest.chooseHardDisk()
    try guest.enter(0x4A)
    #expect(try guest.reaches("Press Return to restart", within: 3_000_000_000))
    #expect(guest.failure == nil)
    // The installer has labelled the disk and built a file system on it.
    let image = try FileHandle(forReadingFrom: disk)
    let label = try #require(try image.read(upToCount: 64))
    try image.close()
    #expect(label.prefix(4) == Data("dlV3".utf8))
    #expect(String(decoding: label[44..<63], as: UTF8.self) == "MacXT HARD DISK-512")
    let allocated = try #require(try disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize)
    #expect(allocated > 200 * 1024 * 1024)
}
