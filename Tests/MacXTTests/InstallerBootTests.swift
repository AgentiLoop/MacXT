import CoreGraphics
import Foundation
import ImageIO
import Testing
import Vision
@testable import MacXT

/// Text recognised on the guest screen, top line first.
func guestScreenText(_ machine: NeXTMachine, savingTo path: String? = nil) throws -> [String] {
    let provider = try #require(CGDataProvider(data: Data(machine.bus.rgbaFrame()) as CFData))
    let image = try #require(CGImage(
        width: NeXTBus.videoWidth, height: NeXTBus.videoHeight, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: NeXTBus.videoWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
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

/// Opt-in: boots the supplied v66 ROM from the NeXTSTEP 3.3 user.iso attached as a disk
/// and works through the installer's questions with key presses, as far as the emulator
/// currently gets. Run it in a release build
/// (`swift test -c release -Xswiftc -enable-testing`); a debug build takes many minutes.
/// MACXT_BOOT_SCREEN names a PNG file to receive the final screen.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_DIAG"] != nil))
func installerWalkthrough() throws {
    let env = ProcessInfo.processInfo.environment
    let rom = try #require(env["MACXT_DIAG_ROM"])
    let media = try #require(env["MACXT_SCSI_MEDIA"])
    let target = try SCSITarget(url: URL(fileURLWithPath: media).appendingPathComponent("user.iso"), medium: .disk)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040, scsiTarget: target)
    var failure: String?
    func advance(_ count: Int) {
        let end = machine.instructions + count
        while machine.instructions < end, failure == nil {
            let before = machine.instructions
            do { try machine.run(instructions: 1000) } catch { failure = "\(error)" }
            if machine.instructions == before && failure == nil { failure = "CPU stopped" }
        }
    }
    /// Looks at the screen every 20 million instructions until `text` is on it.
    func reaches(_ text: String, within limit: Int) throws -> Bool {
        let end = machine.instructions + limit
        while machine.instructions < end, failure == nil {
            advance(20_000_000)
            if try guestScreenText(machine).contains(where: { $0.contains(text) }) { return true }
        }
        return false
    }
    /// Holds a key for 80 ms of guest time, then leaves it up for as long.
    func press(_ keycode: UInt8) throws {
        try machine.bus.key(keycode, down: true)
        advance(500_000)
        try machine.bus.key(keycode, down: false)
        advance(500_000)
    }
    defer {
        print("Installer walkthrough: \(machine.instructions) instructions, PC=$\(String(machine.cpu.programCounter, radix: 16)), failure=\(failure ?? "none")")
        let screen = (try? guestScreenText(machine, savingTo: env["MACXT_BOOT_SCREEN"])) ?? []
        print("---- kernel log ----\n\(guestKernelLog(machine))---- screen ----\n\(screen.joined(separator: "\n"))")
    }

    // The language prompt appeared after about 200 million instructions when this was written.
    #expect(try reaches("Type 1 to use the English language", within: 400_000_000))
    #expect(guestKernelLog(machine).contains("root on sd0"))
    #expect(!guestKernelLog(machine).contains("errno"))

    // "1" and Return choose English; the installer then names the startup disk.
    try press(0x4A)
    try press(0x2A)
    #expect(try reaches("Type 1 to install NEXTSTEP on this disk", within: 100_000_000))
    #expect(failure == nil)
}
