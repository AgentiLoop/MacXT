// ROM-monitor text recognition adapted from MacXT2's ROMConsoleTextReader.swift.
// Source: the supplied ROM's 8×12 console font, MSB left, set bits drawn black.
// MacXT2/Documentation/Provenance.md describes limited historical evidence, not a
// complete provenance certification. No ROM font data is distributed here beyond
// the exclamation-mark signature used to locate the font.

@testable import MacXTMachine

struct ROMConsoleTextReader {
    static let glyphWidth = 8
    static let glyphHeight = 12
    static let exclamationMarkGlyph: [UInt8] = [0x00, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x00, 0x20, 0x00, 0x00, 0x00]

    private var characterOfGlyph: [[UInt8]: Character] = [:]

    /// Finds a complete printable-ASCII font in the supplied ROM.
    init?(bootROMImage: [UInt8]) {
        let signature = Self.exclamationMarkGlyph
        guard bootROMImage.count >= signature.count,
              let exclamationOffset = (0...(bootROMImage.count - signature.count)).first(where: {
                  bootROMImage[$0..<$0 + signature.count].elementsEqual(signature)
              }), exclamationOffset >= Self.glyphHeight else { return nil }
        let fontOffset = exclamationOffset - Self.glyphHeight
        guard fontOffset + (0x7F - 0x20) * Self.glyphHeight <= bootROMImage.count else { return nil }
        for code in 0x21...0x7E {
            let start = fontOffset + (code - 0x20) * Self.glyphHeight
            let glyph = Array(bootROMImage[start..<start + Self.glyphHeight])
            if characterOfGlyph[glyph] == nil { characterOfGlyph[glyph] = Character(UnicodeScalar(UInt8(code))) }
        }
    }

    /// Use the bus's conversion so monochrome, colour and custom screen pitches agree.
    func lines(in machine: NeXTMachine) -> [String] {
        let rgba = machine.bus.rgbaFrame()
        let gray = stride(from: 0, to: rgba.count, by: 4).map { index -> UInt8 in
            rgba[index] == 0 && rgba[index + 1] == 0 && rgba[index + 2] == 0 ? 0 : 255
        }
        return lines(in: gray, width: machine.bus.screen.width, height: machine.bus.screen.height)
    }

    /// Exact black pixels only. Unknown glyphs become spaces; empty lines and edge
    /// whitespace are omitted. This is not an OCR replacement for other guest fonts.
    func lines(in grayPixels: [UInt8], width: Int, height: Int) -> [String] {
        guard width >= Self.glyphWidth, height >= Self.glyphHeight,
              height <= grayPixels.count / width else { return [] }
        var best: (score: Int, lines: [String]) = (0, [])
        for originY in 0..<Self.glyphHeight {
            for originX in 0..<Self.glyphWidth {
                var lines: [String] = []
                for top in stride(from: originY, through: height - Self.glyphHeight, by: Self.glyphHeight) {
                    var line = ""
                    for left in stride(from: originX, through: width - Self.glyphWidth, by: Self.glyphWidth) {
                        var glyph = [UInt8](repeating: 0, count: Self.glyphHeight)
                        for row in 0..<Self.glyphHeight {
                            let start = (top + row) * width + left
                            for column in 0..<Self.glyphWidth where grayPixels[start + column] == 0 {
                                glyph[row] |= 0x80 >> UInt8(column)
                            }
                        }
                        line.append(glyph.allSatisfy { $0 == 0 } ? " " : (characterOfGlyph[glyph] ?? " "))
                    }
                    let trimmed = String(line.reversed().drop { $0 == " " }.reversed().drop { $0 == " " })
                    if !trimmed.isEmpty { lines.append(trimmed) }
                }
                let score = lines.reduce(0) { $0 + $1.filter { $0 != " " }.count }
                if score > best.score { best = (score, lines) }
            }
        }
        return best.lines
    }
}
