import CoreGraphics
import Foundation
import ImageIO
import SCSITargetKit
import Testing
import Vision
@testable import MacXTCore
@testable import MacXTMachine
@MainActor @Test(arguments: [false, true])
func sessionShowsROMDrawingWithoutStartupDelay(color: Bool) async throws {
    let romURL = FileManager.default.temporaryDirectory.appendingPathComponent("startup-display-\(UUID().uuidString).rom")
    defer { try? FileManager.default.removeItem(at: romURL) }
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    // Write the first pixels once, then loop in ROM without starting a kernel.
    let program: [UInt8] = color
        ? [0x33, 0xFC, 0xFF, 0xF0, 0x2C, 0, 0, 0, 0x60, 0xFE]
        : [0x13, 0xFC, 0, 0x55, 0x0B, 0, 0, 0, 0x60, 0xFE]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    try rom.write(to: romURL)
    let session = EmulatorSession(arguments: ["MacXT"])
    defer { session.windowClosed() }
    session.machine = color ? .colorStation : .cube
    session.romURL = romURL
    session.networkOn = false
    session.soundOn = false
    session.microphoneOn = false
    let renderer = try #require(session.renderer)
    session.start()
    try #require(session.running)
    let deadline = ProcessInfo.processInfo.systemUptime + 0.5
    var shown = false
    repeat {
        session.refresh()
        let pixels = try renderer.renderOffscreen(width: 1120, height: 832)
        shown = !pixels[0..<3].elementsEqual(pixels[32..<35])
        if shown { break }
        try await Task.sleep(for: .milliseconds(5))
    } while ProcessInfo.processInfo.systemUptime < deadline
    #expect(shown, "The session discarded the ROM picture during startup")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_STARTUP_HD"] != nil))
func sessionRendersGraphicalBootStages() async throws {
    let env = ProcessInfo.processInfo.environment
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-session-boot-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(env["MACXT_STARTUP_HD"])), to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let session = EmulatorSession(arguments: ["MacXT"])
    defer { session.windowClosed() }
    session.machine = MachineType(color: env["MACXT_STARTUP_COLOR"] != nil, turbo: env["MACXT_STARTUP_TURBO"] != nil)
    session.romURL = URL(fileURLWithPath: try #require(env["MACXT_STARTUP_ROM"]))
    session.hardDiskURL = disk
    session.verboseBoot = false
    session.soundOn = false
    session.microphoneOn = false
    let renderer = try #require(session.renderer)
    if let out = env["MACXT_STARTUP_OUT"] {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    }
    session.start()
    let startDeadline = Date().addingTimeInterval(30)
    while !session.running, Date() < startDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(session.running)
    let deadline = Date().addingTimeInterval(240)
    var stages = Set<String>()
    while Date() < deadline {
        session.refresh()
        let pixels = try renderer.renderOffscreen(width: 1120, height: 832)
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: 1120, height: 832, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: 1120 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " | ")
        let stage: String?
        if text.contains("File Viewer") { stage = "desktop" }
        else if text.contains("OPENSTEP") { stage = "progress" }
        else if text.contains("Testing") || text.contains("Loading") { stage = "rom" }
        else { stage = nil }
        if let stage, stages.insert(stage).inserted {
            print("SESSION BOOT \(stage): \(text)")
            if let out = env["MACXT_STARTUP_OUT"] {
                let url = URL(fileURLWithPath: out).appendingPathComponent("session-\(stage).png")
                let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
                CGImageDestinationAddImage(destination, image, nil)
                #expect(CGImageDestinationFinalize(destination))
            }
        }
        if stages.contains("desktop") { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(stages.contains("rom"), "The session renderer never showed the graphical ROM panel")
    #expect(stages.contains("progress"), "The session renderer never showed the OPENSTEP progress panel")
    #expect(stages.contains("desktop"), "The session renderer never showed File Viewer")
}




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
