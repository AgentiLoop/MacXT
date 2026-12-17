import Foundation
import Testing
@testable import GuestBrowserHost

private func picture(width: Int, height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b) = color(x, y)
            rgba.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: [r, g, b])
        }
    }
    return rgba
}

/// The machine's side of the run-length coding, as WebBrowser.m has it.
private func unpacked(_ data: [UInt8], unit: Int) -> [UInt8] {
    var output: [UInt8] = [], index = 0
    while index < data.count {
        let count = Int(data[index])
        index += 1
        if count < 128 {
            output += data[index..<index + (count + 1) * unit]
            index += (count + 1) * unit
        } else {
            for _ in 0..<count - 126 { output += data[index..<index + unit] }
            index += unit
        }
    }
    return output
}

/// The rectangles of an update: where they are and their pixels, unpacked.
private func rectangles(_ update: [UInt8], depth: WebFrameEncoder.Depth) throws -> [(x: Int, y: Int, width: Int, height: Int, pixels: [UInt8])] {
    var result: [(x: Int, y: Int, width: Int, height: Int, pixels: [UInt8])] = [], index = 0
    func word(_ offset: Int) -> Int { Int(update[offset]) << 8 | Int(update[offset + 1]) }
    // A move of what is shown comes first.
    if update.first == UInt8(ascii: "c") { index = 3 }
    let format = WebFrameEncoder(width: 1, height: 1, depth: depth), gray = depth == .gray
    while index < update.count, update[index] == UInt8(ascii: "r") {
        let length = word(index + 10) << 16 | word(index + 12)
        let data = Array(update[index + 14..<index + 14 + length])
        let pixels = update[index + 9] == 0 ? data : unpacked(data, unit: gray ? 1 : format.bytes(update[index + 9] == 2 ? 4 : 1))
        result.append((word(index + 1), word(index + 3), word(index + 5), word(index + 7), pixels))
        try #require(pixels.count == format.bytes(word(index + 5)) * word(index + 7))
        index += 14 + length
    }
    try #require(index == update.count - 1 && update[index] == UInt8(ascii: "e"))
    return result
}

@Test func webFramesAreConvertedToTheMachinesPixels() {
    // Black, white and the two grays between them, each exactly one of the four levels.
    let grays = picture(width: 8, height: 4) { x, _ in [(0, 0, 0), (85, 85, 85), (170, 170, 170), (255, 255, 255)][x / 2] }
    let gray = WebFrameEncoder(width: 8, height: 4, depth: .gray)
    #expect(grays.withUnsafeBufferPointer { gray.converted($0) } == [0x05, 0xAF, 0x05, 0xAF, 0x05, 0xAF, 0x05, 0xAF])
    // A gray between two levels is dithered: half the pixels one, half the other, the
    // same way every time.
    let between = picture(width: 8, height: 4) { _, _ in (128, 128, 128) }
    let dithered = between.withUnsafeBufferPointer { gray.converted($0) }
    let levels = dithered.flatMap { byte in (0..<4).map { byte >> UInt8(6 - $0 * 2) & 3 } }
    #expect(levels.filter { $0 == 1 }.count == 16 && levels.filter { $0 == 2 }.count == 16)
    #expect(between.withUnsafeBufferPointer { gray.converted($0) } == dithered)
    // Color: four bits each of red, green and blue, then opaque alpha.
    let colors = picture(width: 4, height: 1) { x, _ in [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)][x] }
    let color = WebFrameEncoder(width: 4, height: 1, depth: .color)
    #expect(colors.withUnsafeBufferPointer { color.converted($0) } == [0xF0, 0x0F, 0x0F, 0x0F, 0x00, 0xFF, 0xFF, 0xFF])
    #expect(gray.rowBytes == 2 && color.rowBytes == 8)
    // Eight bits a component: as they are, not dithered, with opaque alpha.
    let shades = picture(width: 2, height: 1) { x, _ in [(100, 150, 200), (1, 2, 254)][x] }
    let trueColor = WebFrameEncoder(width: 2, height: 1, depth: .trueColor)
    #expect(shades.withUnsafeBufferPointer { trueColor.converted($0) } == [100, 150, 200, 0xFF, 1, 2, 254, 0xFF])
    #expect(trueColor.rowBytes == 8)
    // 256 colors: red and green in three bits, blue in two. Thousands: RGB 5-6-5.
    let primaries = picture(width: 4, height: 1) { x, _ in [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)][x] }
    let color256 = WebFrameEncoder(width: 4, height: 1, depth: .color256)
    #expect(primaries.withUnsafeBufferPointer { color256.converted($0) } == [0xE0, 0x1C, 0x03, 0xFF])
    let thousands = WebFrameEncoder(width: 4, height: 1, depth: .thousands)
    #expect(primaries.withUnsafeBufferPointer { thousands.converted($0) } == [0xF8, 0x00, 0x07, 0xE0, 0x00, 0x1F, 0xFF, 0xFF])
    #expect(color256.rowBytes == 4 && thousands.rowBytes == 8)
}

@Test func webRunLengthCodingRoundTrips() {
    for unit in [1, 2, 8] {
        var data: [UInt8] = []
        // A long run, a short one, single units, and a run longer than one count holds.
        data += [UInt8](repeating: 7, count: unit * 5)
        data += (0..<unit * 3).map { UInt8($0 * 11 + 1) }
        data += [UInt8](repeating: 9, count: unit * 2)
        data += (0..<unit * 200).map { UInt8(truncatingIfNeeded: $0 * 5 + $0 / 7) }
        data += [UInt8](repeating: 0xEE, count: unit * 300)
        let packed = WebFrameEncoder.runLength(data[...], unit: unit)
        #expect(unpacked(packed, unit: unit) == data)
        #expect(packed.count < data.count)
    }
    #expect(WebFrameEncoder.runLength([UInt8]()[...], unit: 2).isEmpty)
    #expect(WebFrameEncoder.runLength([5, 6][...], unit: 2) == [0, 5, 6])
    #expect(WebFrameEncoder.runLength([UInt8](repeating: 3, count: 258)[...], unit: 2) == [255, 3, 3])
}

@Test(arguments: [WebFrameEncoder.Depth.gray, .color256, .color, .thousands, .trueColor]) func webFramesSendOnlyWhatChanged(depth: WebFrameEncoder.Depth) throws {
    let width = 96, height = 70
    var encoder = WebFrameEncoder(width: width, height: height, depth: depth)
    func converted(_ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        picture(width: width, height: height, color).withUnsafeBufferPointer { encoder.converted($0) }
    }
    // The first picture goes whole: bands of up to 48 rows.
    let white = converted { _, _ in (255, 255, 255) }
    var update = encoder.update(to: white)
    var rects = try rectangles(update, depth: depth)
    #expect(rects.map(\.y) == [0, 48] && rects.map(\.height) == [48, 22] && rects.allSatisfy { $0.x == 0 && $0.width == 96 })
    #expect(rects.flatMap(\.pixels) == white)
    // Flat white packs well: a few bytes for each rectangle.
    #expect(update.count < (depth == .trueColor ? 400 : 200))
    // The same again changes nothing.
    #expect(encoder.update(to: white).isEmpty)
    // One black pixel: only its row, as narrow as it (gray: the byte of four pixels).
    let dotted = converted { x, y in x == 70 && y == 40 ? (0, 0, 0) : (255, 255, 255) }
    update = encoder.update(to: dotted)
    rects = try rectangles(update, depth: depth)
    let left = depth == .gray ? 68 : 70, narrow = depth == .gray ? 4 : 1
    #expect(rects.count == 1 && rects[0].x == left && rects[0].y == 40 && rects[0].width == narrow && rects[0].height == 1)
    #expect(rects[0].pixels == Array(dotted[(40 * encoder.rowBytes + encoder.bytes(left))...].prefix(encoder.bytes(narrow))))
    // Changes in the rows of a band are one rectangle, from the leftmost change to the
    // rightmost; a dithered color packs by its pattern of four pixels.
    let striped = converted { x, y in y < 32 && x >= 32 ? (100, 150, 200) : x == 70 && y == 40 ? (0, 0, 0) : (255, 255, 255) }
    update = encoder.update(to: striped)
    rects = try rectangles(update, depth: depth)
    #expect(rects.count == 1 && rects[0].x == 32 && rects[0].y == 0 && rects[0].width == 64 && rects[0].height == 32)
    #expect(update.count < 400)
    // Forgotten, everything is sent again.
    encoder.invalidate()
    #expect(try rectangles(encoder.update(to: striped), depth: depth).flatMap(\.pixels) == striped)
}
@Test(arguments: [WebFrameEncoder.Depth.gray, .color256, .color, .thousands, .trueColor]) func webScrolledPagesMoveWhatIsShown(depth: WebFrameEncoder.Depth) throws {
    let width = 64, height = 70
    var encoder = WebFrameEncoder(width: width, height: height, depth: depth)
    // A page with a different row everywhere, seen from `top` down.
    func page(top: Int) -> [UInt8] {
        picture(width: width, height: height) { x, y in
            let row = y + top
            return (UInt8(truncatingIfNeeded: row * 37), UInt8(truncatingIfNeeded: row * 11 + x), UInt8(truncatingIfNeeded: row * 5))
        }.withUnsafeBufferPointer { encoder.converted($0, top: top) }
    }
    _ = encoder.update(to: page(top: 0))
    // Scrolled down 10 (also by a number of rows the dithering does not repeat in): the
    // machine moves what it shows up 10 and is sent only the 10 new rows at the bottom.
    var update = encoder.update(to: page(top: 10), scrolled: 10)
    #expect(Array(update.prefix(3)) == [UInt8(ascii: "c"), 0, 10])
    var rects = try rectangles(update, depth: depth)
    #expect(rects.count == 1 && rects[0].y == 60 && rects[0].height == 10 && rects[0].x == 0 && rects[0].width == width)
    #expect(rects[0].pixels == Array(page(top: 10)[(60 * encoder.rowBytes)...]))
    // Back up 3: moved down, the 3 new rows at the top sent.
    update = encoder.update(to: page(top: 7), scrolled: -3)
    #expect(Array(update.prefix(3)) == [UInt8(ascii: "c"), 0xFF, 0xFD])
    rects = try rectangles(update, depth: depth)
    #expect(rects.count == 1 && rects[0].y == 0 && rects[0].height == 3)
    // A guess that is wrong moves nothing: the picture is sent as it differs.
    update = encoder.update(to: page(top: 7).map { $0 ^ 0x10 }, scrolled: 20)
    #expect(update.first == UInt8(ascii: "r"))
}
@Test func webLowerColorModesReduceScrollingPayload() throws {
    let width = 256, height = 96, distance = 13
    var sizes: [Int] = []
    for depth in [WebFrameEncoder.Depth.color256, .color, .thousands, .trueColor] {
        var encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        func page(_ top: Int) -> [UInt8] {
            picture(width: width, height: height) { x, y in
                // Deterministic, detailed image: avoid measuring only flat-color RLE.
                var value = UInt32((y + top) * width + x) &+ 1
                value ^= value << 13
                value ^= value >> 17
                value ^= value << 5
                return (UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16))
            }.withUnsafeBufferPointer { encoder.converted($0, top: top) }
        }
        _ = encoder.update(to: page(0))
        let update = encoder.update(to: page(distance), scrolled: distance)
        let rects = try rectangles(update, depth: depth)
        #expect(update.prefix(3) == [UInt8(ascii: "c"), 0, UInt8(distance)])
        #expect(rects.reduce(0) { $0 + $1.width * $1.height } == width * distance)
        #expect(rects.flatMap(\.pixels) == Array(page(distance).suffix(encoder.rowBytes * distance)))
        sizes.append(update.count)
    }
    // Same resolution and exposed rows; 1 or 2 bytes per pixel instead of 4.
    #expect(sizes[0] * 3 < sizes[3])
    #expect(sizes[1] * 3 < sizes[3] * 2)
    #expect(sizes[2] * 3 < sizes[3] * 2)
}
@Test func webSparseBandsPreserveUnchangedRows() throws {
    for depth in [WebFrameEncoder.Depth.gray, .color256, .color, .thousands, .trueColor] {
        for width in [1, 7, 65] {
            for gap in [1, 7, 8, 9, 47, 48] {
                let height = 101
                var encoder = WebFrameEncoder(width: width, height: height, depth: depth)
                let before = [UInt8](repeating: 0, count: encoder.rowBytes * height)
                var after = before
                for y in stride(from: 0, to: height, by: gap) {
                    after[y * encoder.rowBytes + (y % encoder.rowBytes)] = 0xFF
                }
                _ = encoder.update(to: before)
                let packet = encoder.update(to: after)
                var rebuilt = before
                for rect in try rectangles(packet, depth: depth) {
                    let count = encoder.bytes(rect.width), left = encoder.bytes(rect.x)
                    for row in 0..<rect.height {
                        let start = (rect.y + row) * encoder.rowBytes + left
                        let payload = rect.pixels[row * count..<(row + 1) * count]
                        #expect(payload.elementsEqual(after[start..<start + count]))
                        rebuilt.replaceSubrange(start..<start + count, with: payload)
                    }
                }
                #expect(rebuilt == after)
                #expect(encoder.update(to: after).isEmpty)
                #expect(!encoder.update(to: before).isEmpty)
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SPARSE_BENCHMARK"] == "1"))
func webSparseUpdateBenchmark() {
    for depth in [WebFrameEncoder.Depth.color256, .trueColor] {
        let width = 1120, height = 832
        var encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        let before = [UInt8](repeating: 0, count: encoder.rowBytes * height)
        var after = before
        for y in stride(from: 0, to: height, by: 8) {
            after[y * encoder.rowBytes + encoder.bytes(width / 2)] = 0xFF
        }
        _ = encoder.update(to: before)
        let forward = encoder.update(to: after), backward = encoder.update(to: before)
        let checksum = (forward + backward).reduce(UInt64(0)) { ($0 &* 31) &+ UInt64($1) }
        #expect(checksum == (depth == .color256 ? 7650190190836670304 : 4215821728691200792))
        var samples: [Double] = []
        for _ in 0..<7 {
            var packets: [[UInt8]] = []
            packets.reserveCapacity(100)
            let start = ProcessInfo.processInfo.systemUptime
            for n in 0..<100 { packets.append(encoder.update(to: n & 1 == 0 ? after : before)) }
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            for (n, packet) in packets.enumerated() { #expect(packet == (n & 1 == 0 ? forward : backward)) }
        }
        print("SPARSE depth \(depth.rawValue) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(checksum)")
    }
}



@Test func webMessagesAreTakenWhenComplete() {
    func length(_ text: String, _ rest: [UInt8] = []) -> Int? { WebBrowserService.messageLength(Array(text.utf8) + rest) }
    #expect(length("") == nil)
    #expect(length("H") == 6 && length("S") == 5 && length("W") == 5 && length("V") == 4 && length("M") == 7 && length("K") == 7)
    #expect(length("B") == 1 && length("F") == 1 && length("R") == 1 && length("X") == 1 && length("A") == 1)
    #expect(length("T") == 2 && length("D") == 2)
    // An address: its length follows the letter.
    #expect(length("U") == nil && length("U", [0]) == nil && length("U", [0, 5]) == 8)
    // A file: name, then size; "none" has no data.
    #expect(length("P", [0, 3]) == nil && length("P", [0, 3, 1, 2, 3, 0, 1, 0, 0]) == 7 + 3 + 65_536)
    #expect(length("P", [0, 0, 0xFF, 0xFF, 0xFF, 0xFF]) == 7)
    // Anything else is not a browser talking.
    #expect(length("z") == 0 && length("G", [69, 84]) == 0)
}
@Test func webAddressesComeFromWhatIsTyped() {
    #expect(WebPage.address("example.com")?.absoluteString == "https://example.com")
    #expect(WebPage.address(" http://127.0.0.1:8080/a ")?.absoluteString == "http://127.0.0.1:8080/a")
    #expect(WebPage.address("next computer")?.absoluteString == "https://duckduckgo.com/lite/?q=next%20computer")
    #expect(WebPage.address("nextstep")?.absoluteString == "https://duckduckgo.com/lite/?q=nextstep")
    #expect(WebPage.address("about:blank")?.absoluteString == "about:blank")
    #expect(WebPage.address("   ") == nil)
}

@Test func webTextSmoothingIsTakenAwayInPart() {
    #expect(WebBrowserService.messageLength(Array("T".utf8)) == 2)
    // Black, a gray between, white: the gray goes to the nearer of black and white of
    // its neighbours (white) by the part of the smoothing taken away; the ends stay.
    let edge = picture(width: 3, height: 1) { x, _ in [(0, 0, 0), (128, 128, 128), (255, 255, 255)][x] }
    func middle(_ smoothing: Int) -> UInt8 { WebFrameEncoder.sharpened(edge, width: 3, height: 1, smoothing: smoothing)[4] }
    #expect(middle(100) == 128 && middle(99) == 129 && middle(50) == 191 && middle(0) == 255)
    let none = WebFrameEncoder.sharpened(edge, width: 3, height: 1, smoothing: 0)
    #expect(Array(none[0..<3]) == [0, 0, 0] && Array(none[8..<11]) == [255, 255, 255])
}

