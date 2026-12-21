import CoreImage
import EmulatorAudio
import Vision
import Foundation
import Testing
@testable import MacXTMachine

// F1: Clock/CLEANROOM_SPEC.md §5.3 records the ROM's own configuration prompt:
// NVRAM byte 14 bit 6 enables sound-out tests. No disks or external harnesses are used.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SOUND_ROM"] != nil),
      .serialized, arguments: MachineType.allCases)
func romSoundDiagnostics(board: MachineType) throws {
    let env = ProcessInfo.processInfo.environment
    let path = try #require(env[board.isTurbo ? "MACXT_SOUND_TURBO_ROM" : "MACXT_SOUND_ROM"])
    let rom = try Data(contentsOf: URL(fileURLWithPath: path))
    for soundTest in [false, true] {
        let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board)
        machine.bootCommand = ""
        var nvram = machine.clockRAM
        nvram[14] = soundTest ? 0x49 : 0x09
        let sum = stride(from: 0, to: 30, by: 2).reduce(UInt32(0)) {
            $0 + UInt32(nvram[$1]) * 256 + UInt32(nvram[$1 + 1])
        }
        let folded = (sum & 0xFFFF) + (sum >> 16)
        let checksum = UInt16(truncatingIfNeeded: ~((folded & 0xFFFF) + (folded >> 16)))
        nvram[30] = UInt8(checksum >> 8)
        nvram[31] = UInt8(truncatingIfNeeded: checksum)
        machine.clockRAM = nvram
        let sink = SoundBuffer()
        machine.soundSink = sink
        var samples = 0, nonzero = 0
        // Drain every 10 ms so a completed tone is not lost to the host ring buffer.
        for _ in 0..<4_000 {
            try machine.run(instructions: machine.instructions(forMicroseconds: 10_000), skippingIdle: true)
            try #require(!machine.isStopped)
            let output = sink.take(frames: SoundBuffer.rate)
            samples += output.count
            nonzero += output.filter { $0 != 0 }.count
        }
        // Magnify the ROM's bitmap font before recognition; native-size OCR splits
        // words and mistakes the small 'a' and 'd' glyphs for digits.
        let image = CIImage(bitmapData: Data(machine.rgbaFrame()),
                            bytesPerRow: machine.screen.width * 4,
                            size: CGSize(width: machine.screen.width, height: machine.screen.height),
                            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            .transformed(by: CGAffineTransform(scaleX: 3, y: 3))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(ciImage: image).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " | ")
        print("ROM SOUND \(board.rawValue) enabled=\(soundTest) samples=\(samples) nonzero=\(nonzero) TEXT \(text)")
        #expect(text.localizedCaseInsensitiveContains("test passed"))
        #expect(!text.localizedCaseInsensitiveContains("failed"))
        #expect(text.contains("Sound Out") == soundTest)
        if soundTest {
            #expect(nonzero > 0, "Enabled ROM sound diagnostics must deliver nonzero samples")
        } else {
            #expect(samples == 0, "Control run must not deliver sound samples")
        }
    }
}
