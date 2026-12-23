import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// `--windowless` (Windowless.swift): options, scripts, the run and its PNG files.

/// SSP $04010000, PC $100: blacks out the first 2,048 pixels of the screen with the pixel
/// loop, then branches to itself for ever.
private func screenROM() throws -> String {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    let words: [UInt16] = [0x203C, 0xFFFF, 0xFFFF,                    // MOVE.L #-1,D0
                           0x227C, 0x0000, 0x0100,                    // MOVEA.L #256,A1
                           0x267C, UInt16(NeXTBus.videoBase >> 16), 0] // MOVEA.L #video,A3
        + HostRoutines.pixelLoop + [0x60FE]                            // BRA *
    for (index, word) in words.enumerated() {
        rom[0x100 + index * 2] = UInt8(word >> 8)
        rom[0x101 + index * 2] = UInt8(truncatingIfNeeded: word)
    }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("windowless-\(UUID().uuidString).rom").path
    try rom.write(to: URL(fileURLWithPath: path))
    return path
}

/// The pixel at (x, y) of a PNG file as RGB.
private func pixel(_ path: String, _ x: Int, _ y: Int) -> [UInt8]? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let data = context.data else { return nil }
    let bytes = data.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    let at = (y * image.width + x) * 4
    return [bytes[at], bytes[at + 1], bytes[at + 2]]
}

@Test func windowlessScriptsAreRead() throws {
    let script = """
        # comment line
        wait 250          # a quarter of a guest second
        move -3 7
        down
        up
        rdown
        rup
        keydown 2A 08
        keyup 0x2a
        key 3
        snap /tmp/a.png

        """
    #expect(try Windowless.commands(in: script) == [
        .wait(milliseconds: 250), .move(dx: -3, dy: 7),
        .button(left: true, down: true), .button(left: true, down: false),
        .button(left: false, down: true), .button(left: false, down: false),
        .key(0x2A, modifiers: 0x08, down: true), .key(0x2A, modifiers: 0, down: false),
        .key(0x03, modifiers: 0, down: true), .key(0x03, modifiers: 0, down: false),
        .snap("/tmp/a.png"),
    ])
    for bad in ["wait", "wait -1", "move 1", "keydown XY", "key 2A 1FF", "jump 3", "down 1"] {
        #expect(throws: Windowless.Refusal.self, "\(bad)") { try Windowless.commands(in: "wait 1\n" + bad) }
    }
    do {
        _ = try Windowless.commands(in: "wait 1\nfly away")
    } catch let refusal as Windowless.Refusal {
        #expect(refusal.words.hasPrefix("line 2:"))
    }
}

@MainActor @Test func windowlessRunsTheBudgetAndWritesTheScreen() throws {
    let rom = try screenROM()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("windowless-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent("script.txt")
    let early = folder.appendingPathComponent("early.png").path
    try "snap \(early)\nwait 1\nkey 2A\nmove 4 4\nwait 1\n".write(to: script, atomically: true, encoding: .utf8)
    let final = folder.appendingPathComponent("final.png").path

    let run = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--no-cd-drive", "--instructions", "200000",
                                         "--script", script.path, "--screenshot", final])
    #expect(run.run() == .budget)
    #expect(run.machine.instructions == 200_000)
    // Before the guest ran the screen was white; at the end its first row is black.
    #expect(pixel(early, 0, 0) == [255, 255, 255])
    #expect(pixel(final, 0, 0) == [0, 0, 0])
    #expect(pixel(final, 1119, 0) == [0, 0, 0])
    #expect(pixel(final, 0, 831) == [255, 255, 255])
}

@MainActor @Test func windowlessStopsAtTheEndOfAScriptWithoutABudget() throws {
    let rom = try screenROM()
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("windowless-\(UUID().uuidString).txt")
    try "wait 2\n".write(to: script, atomically: true, encoding: .utf8)
    let run = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--no-cd-drive", "--script", script.path])
    #expect(run.run() == .script)
    #expect(run.machine.instructions == run.machine.bus.instructions(forMicroseconds: 2_000))
    // A budget smaller than the script ends the run first.
    let short = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--no-cd-drive", "--script", script.path,
                                           "--instructions", "100"])
    #expect(short.run() == .budget)
    #expect(short.machine.instructions == 100)
}

@MainActor @Test func windowlessRefusesWhatItCannotFollow() throws {
    let rom = try screenROM()
    for arguments in [["--windowless"], ["--windowless", "--rom", rom], ["--windowless", "--rom", rom, "--instructions", "0"],
                      ["--windowless", "--rom", rom, "--instructions", "9", "--screen", "1x1"],
                      ["--windowless", "--rom", rom, "--instructions", "9", "--hd", "/no/such/disk"],
                      ["--windowless", "--rom", rom, "--script", "/no/such/script"],
                      ["--windowless", "--rom", rom, "--instructions", "9", "--sound-output"],
                      ["--windowless", "--rom", rom, "--instructions", "9", "--sound-output", "/no/such/folder/a.wav"],
                      ["--windowless", "--rom", rom, "--instructions", "9", "--clock", "-5"]] {
        #expect(throws: Windowless.Refusal.self, "\(arguments)") { try Windowless(arguments: ["MacXT"] + arguments) }
    }
    let plain = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--instructions", "9", "--no-host-routines"])
    #expect(!plain.machine.runsHostRoutines)
    let pinned = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--instructions", "9", "--clock", "900000000"])
    #expect(pinned.machine.bus.clockSeconds == 900_000_000)
}

@MainActor @Test func windowlessWritesTheSoundOfTheRun() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("windowless-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: path) }
    let run = try Windowless(arguments: ["MacXT", "--windowless", "--rom", try screenROM(), "--no-cd-drive", "--instructions", "9",
                                         "--sound-output", path.path])
    #expect(try Data(contentsOf: path).count == 44)
    let samples: [Int16] = [1, -2, 300, -32768]
    try #require(run.machine.soundSink).append(samples)
    #expect(run.run() == .budget)
    let file = try AVAudioFile(forReading: path, commonFormat: .pcmFormatInt16, interleaved: true)
    #expect(file.fileFormat.sampleRate == 44_100 && file.fileFormat.channelCount == 2 && file.length == 2)
    let sound = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2))
    try file.read(into: sound)
    #expect(Array(UnsafeBufferPointer(start: sound.int16ChannelData?[0], count: 4)) == samples)
}
