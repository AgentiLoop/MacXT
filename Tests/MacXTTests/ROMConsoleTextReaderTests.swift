import Foundation
import Testing
@testable import MacXTMachine

@Suite struct ROMConsoleTextReaderTests {
    private func font() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 95 * 12)
        var seed: UInt32 = 0x1234_5678
        for code in 0x21...0x7E {
            for row in 0..<12 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[(code - 0x20) * 12 + row] = UInt8(truncatingIfNeeded: seed >> 24)
            }
        }
        bytes.replaceSubrange(12..<24, with: ROMConsoleTextReader.exclamationMarkGlyph)
        return bytes
    }

    private func draw(_ text: String, font: [UInt8], pixels: inout [UInt8], width: Int, x: Int, y: Int) {
        for (cell, code) in text.utf8.enumerated() {
            for row in 0..<12 {
                let bits = font[(Int(code) - 0x20) * 12 + row]
                for column in 0..<8 where bits & (0x80 >> column) != 0 {
                    pixels[(y + row) * width + x + cell * 8 + column] = 0
                }
            }
        }
    }

    @Test(arguments: 0..<96)
    func findsEveryCellAlignment(origin: Int) throws {
        let font = font()
        let reader = try #require(ROMConsoleTextReader(bootROMImage: font))
        let width = 96, height = 60
        var pixels = [UInt8](repeating: 255, count: width * height)
        let x = origin % 8, y = origin / 8
        draw(" NeXT> ", font: font, pixels: &pixels, width: width, x: x, y: y)
        draw("A B!", font: font, pixels: &pixels, width: width, x: x, y: y + 24)
        #expect(reader.lines(in: pixels, width: width, height: height) == ["NeXT>", "A B!"])
    }

    @Test func missingAndTruncatedFonts() {
        #expect(ROMConsoleTextReader(bootROMImage: []) == nil)
        #expect(ROMConsoleTextReader(bootROMImage: Array(repeating: 0, count: 2048)) == nil)
        #expect(ROMConsoleTextReader(bootROMImage: ROMConsoleTextReader.exclamationMarkGlyph) == nil)
        #expect(ROMConsoleTextReader(bootROMImage: Array(font().dropLast())) == nil)
        #expect(ROMConsoleTextReader(bootROMImage: [0xFF, 0xFF, 0xFF] + font()) != nil)
    }

    @Test func blankUnknownAndInvalidFrames() throws {
        let font = font()
        let reader = try #require(ROMConsoleTextReader(bootROMImage: font))
        #expect(reader.lines(in: Array(repeating: 255, count: 96 * 36), width: 96, height: 36).isEmpty)
        #expect(reader.lines(in: [], width: 0, height: 0).isEmpty)
        #expect(reader.lines(in: [0], width: -1, height: 12).isEmpty)
        #expect(reader.lines(in: [0], width: 96, height: 36).isEmpty)
        #expect(reader.lines(in: Array(repeating: 0, count: 8 * 12), width: 8, height: 12).isEmpty)
        var pixels = [UInt8](repeating: 255, count: 96 * 36)
        draw("A B", font: font, pixels: &pixels, width: 96, x: 0, y: 0)
        for row in 0..<12 { for column in 8..<16 { pixels[row * 96 + column] = 0 } }
        #expect(reader.lines(in: pixels, width: 96, height: 36) == ["A B"])
    }

    // Local ROMs only: no images or extracted fonts are checked into the repository.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ROM_CONSOLE_TEST"] != nil),
          arguments: MachineType.allCases)
    func readsRealMonitor(board: MachineType) throws {
        let env = ProcessInfo.processInfo.environment
        let path = try #require(env[board.isTurbo ? "MACXT_DIAG_TURBO_ROM" : "MACXT_DIAG_ROM"])
        let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: path)), model: .m68040, machine: board)
        machine.bootCommand = ""
        let reader = try #require(ROMConsoleTextReader(bootROMImage: machine.bus.rom))
        var lines: [String] = []
        for _ in 0..<20 {
            try machine.run(instructions: 20_000_000)
            lines = reader.lines(in: machine)
            if lines.contains(where: { $0.contains("NeXT>") }) {
                print("ROM console \(board.rawValue): \(machine.instructions) instructions; \(lines.joined(separator: " | "))")
                return
            }
        }
        Issue.record("No exact monitor prompt on \(board.rawValue): \(lines)")
    }
}
