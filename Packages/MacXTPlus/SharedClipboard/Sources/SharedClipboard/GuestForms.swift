// Styled text and pictures as NeXTSTEP reads them. From CLEANROOM_SPEC.md, 5.
// Manual: TIFF Revision 6.0 (Aldus, 1992), sections 2 to 6. The Rich Text is that of files NeXTSTEP's
//   Edit wrote: characters over 127 as they are in its encoding, \fc and \cf for colors.

import AppKit

enum GuestRichText {
    /// NeXTSTEP has a font of each kind; the Mac's are shown in the one like them.
    static let fonts = ["\\fswiss Helvetica", "\\fnil Times-Roman", "\\fmodern Courier"]

    private static func font(like font: NSFont) -> Int {
        let traits = font.fontDescriptor.symbolicTraits, family = font.familyName ?? ""
        if font.isFixedPitch || traits.contains(.monoSpace) || family.hasPrefix("Courier") { return 2 }
        // The classes from 1 to 7, but 6, are those with serifs (NSFontDescriptor).
        let kind = traits.rawValue >> 28
        return family.hasPrefix("Times") || (1...7).contains(kind) && kind != 6 ? 1 : 0
    }

    /// Each stretch says all of its style, so none depends on the one before it.
    static func encode(_ text: NSAttributedString) -> [UInt8] {
        let string = text.string as NSString
        var colors: [String] = [], body: [UInt8] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, _, paragraph, _ in
            let style = text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
            let side = switch style.alignment { case .center: "\\qc"; case .right: "\\qr"; default: "\\ql" }
            body += Array("\\pard\(side)\\li\(Int(style.headIndent * 20))\\fi\(Int((style.firstLineHeadIndent - style.headIndent) * 20))".utf8)
            text.enumerateAttributes(in: paragraph) { attributes, range, _ in
                let font = attributes[.font] as? NSFont ?? .userFont(ofSize: 12) ?? .systemFont(ofSize: 12)
                let traits = font.fontDescriptor.symbolicTraits
                var words = "\\f\(self.font(like: font))\\fs\(Int((font.pointSize * 2).rounded()))"
                words += (traits.contains(.bold) ? "\\b" : "\\b0") + (traits.contains(.italic) ? "\\i" : "\\i0")
                words += (attributes[.underlineStyle] as? Int ?? 0) != 0 ? "\\ul" : "\\ulnone"
                words += "\\cf\(color(attributes[.foregroundColor] as? NSColor, &colors)) "
                body += Array(words.utf8) + escaped(string.substring(with: range))
            }
        }
        let table = fonts.enumerated().map { "\\f\($0)\($1);" }.joined()
        return Array("{\\rtf0\\ansi{\\fonttbl\(table)}\n{\\colortbl;\(colors.joined())}\n".utf8) + body + Array("\n}\n".utf8)
    }

    /// Its place in the table of colors; 0: the usual one. Light text, made for a dark page, has that too: the page is white in NeXTSTEP.
    private static func color(_ color: NSColor?, _ colors: inout [String]) -> Int {
        guard let color = color?.usingColorSpace(.sRGB) else { return 0 }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        guard parts.contains(where: { $0 > 0 }), parts.contains(where: { $0 < 216 }) else { return 0 }
        let entry = "\\red\(parts[0])\\green\(parts[1])\\blue\(parts[2]);"
        if let place = colors.firstIndex(of: entry) { return place + 1 }
        colors.append(entry)
        return colors.count
    }

    private static func escaped(_ text: String) -> [UInt8] {
        // A picture in the text stays behind.
        ClipboardContents.bytes(text.replacingOccurrences(of: "\u{FFFC}", with: "")).flatMap { byte -> [UInt8] in
            switch byte {
            case UInt8(ascii: "\\"), UInt8(ascii: "{"), UInt8(ascii: "}"), 10: [UInt8(ascii: "\\"), byte]
            case 9, 32...: [byte]
            default: []
            }
        }
    }
}

enum GuestPicture {
    /// The guest's screen has at most 1920 x 1080.
    static let longestSide = 2048.0

    /// A TIFF of red, green and blue bytes, one pixel to a point, on white; empty: it cannot be drawn.
    static func encode(_ picture: NSBitmapImageRep) -> [UInt8] {
        let scale = min(1, longestSide / max(picture.size.width, picture.size.height, 1))
        let width = Int(picture.size.width * scale), height = Int(picture.size.height * scale)
        guard width > 0, height > 0, let image = picture.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let pixels = page.data else { return [] }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        page.setFillColor(CGColor(gray: 1, alpha: 1))
        page.fill(area)
        page.interpolationQuality = .high
        page.draw(image, in: area)

        // Tag, type (3 short, 4 long), count, value; the bits of the three samples lie behind the table.
        let count = width * height * 3, table = 10, bits = 8 + 2 + table * 12 + 4, start = bits + 6
        let entries = [(256, 4, 1, width), (257, 4, 1, height), (258, 3, 3, bits), (259, 3, 1, 1), (262, 3, 1, 2),
                       (273, 4, 1, start), (277, 3, 1, 3), (278, 4, 1, height), (279, 4, 1, count), (284, 3, 1, 1)]
        func big(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        var file = Array("MM".utf8) + big(42, 2) + big(8, 4) + big(table, 2)
        for (tag, type, number, value) in entries {
            file += big(tag, 2) + big(type, 2) + big(number, 4) + (type == 3 && number == 1 ? big(value, 2) + [0, 0] : big(value, 4))
        }
        file += big(0, 4) + [0, 8, 0, 8, 0, 8]
        file.reserveCapacity(start + count)
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        for pixel in 0..<width * height { file.append(contentsOf: UnsafeBufferPointer(start: bytes + pixel * 4, count: 3)) }
        return file
    }

    /// Drawn anew: not every program on the Mac reads the few bits of NeXTSTEP's pictures.
    static func decode(_ bytes: [UInt8]) -> NSBitmapImageRep? {
        guard let image = NSBitmapImageRep(data: Data(bytes))?.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        page.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return page.makeImage().map { NSBitmapImageRep(cgImage: $0) }
    }
}
