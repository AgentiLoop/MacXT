import CoreGraphics
import Foundation
import ImageIO
import SCSITargetKit
import Testing
import Vision
@testable import MacXTCore

/// Opt-in real boot check. The supplied disk is copied before the emulator opens it.
/// MACXT_STARTUP_HD and MACXT_STARTUP_ROM supply the source disk and ROM;
/// MACXT_STARTUP_COLOR selects color, MACXT_STARTUP_OUT receives published frames.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_STARTUP_HD"] != nil))
func startupPictureRealBoot() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_STARTUP_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-startup-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let rom = URL(fileURLWithPath: try #require(env["MACXT_STARTUP_ROM"]))
    let color = env["MACXT_STARTUP_COLOR"] != nil
    let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: .m68040,
                                  machine: MachineType(color: color, turbo: false),
                                  scsiTargets: [0: SCSITarget(writableDisk: disk)], floppyDrive: true)
    machine.bootROMAtNormalSpeed = true
    let screen = machine.bus.screen
    let emulator = Emulator(machine: machine, hideStartupVideo: true)
    let blank = emulator.latest().video
    if let out = env["MACXT_STARTUP_OUT"] {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    }
    emulator.start()
    defer { emulator.stop() }
    let deadline = Date().addingTimeInterval(480)
    var firstPicture = false, desktop = false, seenFrame = 0
    while Date() < deadline {
        let snapshot = emulator.latest()
        try #require(snapshot.failure == nil)
        if snapshot.frame == 0 {
            #expect(snapshot.video == blank)
        } else if snapshot.frame != seenFrame {
            seenFrame = snapshot.frame
            let rgba = NeXTBus.rgba(video: snapshot.video, color: color, turbo: false, screen: screen)
            let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
            let image = try #require(CGImage(width: screen.width, height: screen.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: screen.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            desktop = text.contains { $0.contains("File Viewer") }
            if !firstPicture || desktop {
                print("STARTUP frame \(snapshot.frame), instructions \(snapshot.instructions): " + text.joined(separator: " | "))
                if let out = env["MACXT_STARTUP_OUT"] {
                    let url = URL(fileURLWithPath: out).appendingPathComponent(firstPicture ? "desktop.png" : "first.png")
                    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
                    CGImageDestinationAddImage(destination, image, nil)
                    #expect(CGImageDestinationFinalize(destination))
                }
            }
            firstPicture = true
            if desktop { break }
        }
        Thread.sleep(forTimeInterval: 0.01)
    }
    #expect(firstPicture, "No OS drawing was published")
    #expect(desktop, "File Viewer did not appear in a published snapshot")
}
