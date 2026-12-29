import GuestBrowserHost
import AppKit
import Foundation
import Testing
import WebKit
@testable import GuestBrowserHost

@MainActor @Test func webFontsSwitchAndRestoreWithoutChangingPageContent() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    #expect(WebBrowserService.messageLength([UInt8(ascii: "N")]) == 2)
    #expect(WebBrowserService.messageLength([UInt8(ascii: "N"), 1]) == 2)
    let page = WebPage(width: 800, height: 600)
    defer { page.close() }
    #expect(!page.nextFonts)
    let html = """
        <style>body{font-family:Arial,sans-serif} #serif{font-family:Georgia,serif;font-size:19px;font-weight:700;font-style:italic}
        #mono{font-family:Menlo,monospace} #icon{font-family:'Test Icons'} #icon::before{content:'x';font-family:'Test Icons'}</style>
        <p id='serif'>Serif</p><code id='mono'>Code</code><span id='icon'>&#xe001;</span><input id='input' value='keep me'>
        <iframe srcdoc="<p id='child' style='font-family:Georgia,serif'>Child</p>"></iframe>
        """
    func js(_ source: String) async throws -> String {
        try await page.view.evaluateJavaScript(source) as? String ?? ""
    }
    func wait(_ source: String, equals expected: String) async throws {
        for _ in 0..<100 {
            if (try? await js(source)) == expected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await js(source) == expected)
    }
    let serif = "getComputedStyle(document.getElementById('serif')).fontFamily"
    page.view.loadHTMLString(html, baseURL: nil)
    try await wait("String(!!document.getElementById('serif'))", equals: "true")
    try await wait("document.readyState", equals: "complete")
    let original = try await js(serif)
    var statuses: [String] = []
    page.onStatus = { statuses.append($0) }
    func snapshot() async throws -> [UInt8] {
        try await Task.sleep(for: .milliseconds(200))
        return try #require(await photograph(of: page))
    }
    let macPixels = try await snapshot()
    page.setNextFonts(true)
    try await wait(serif, equals: "Times, serif")
    let nextPixels = try await snapshot()
    #expect(macPixels != nextPixels)
    #expect(statuses.contains("NeXT fonts applied."))
    #expect(try await js("getComputedStyle(document.getElementById('mono')).fontFamily") == "Courier, monospace")
    #expect(try await js("getComputedStyle(document.body).fontFamily") == "Helvetica, sans-serif")
    #expect(try await js("getComputedStyle(document.getElementById('icon')).fontFamily").contains("Test Icons"))
    #expect(try await js("getComputedStyle(document.getElementById('icon'),'::before').fontFamily").contains("Test Icons"))
    #expect(try await js("getComputedStyle(document.getElementById('serif')).fontSize") == "19px")
    #expect(try await js("getComputedStyle(document.getElementById('serif')).fontWeight") == "700")
    #expect(try await js("getComputedStyle(document.getElementById('serif')).fontStyle") == "italic")
    #expect(try await js("getComputedStyle(document.getElementById('serif')).webkitFontSmoothing") == "none")
    let child = "getComputedStyle(document.querySelector('iframe').contentDocument.getElementById('child')).fontFamily"
    try await wait(child, equals: "Times, serif")
    _ = try await js("document.body.insertAdjacentHTML('beforeend', '<p id=dynamic style=font-family:monospace>New text</p>'); 'ok'")
    try await wait("getComputedStyle(document.getElementById('dynamic')).fontFamily", equals: "Courier, monospace")
    page.setNextFonts(false)
    try await wait(serif, equals: original)
    try await wait(child, equals: "Georgia, serif")
    #expect(try await js("document.getElementById('input').value") == "keep me")
    #expect(try await js("String(document.querySelectorAll('[data-macxt-font]').length)") == "0")
    #expect(statuses.contains("Mac fonts restored."))
    _ = try await js("document.getElementById('dynamic').remove(); 'ok'")
    #expect(try await snapshot() == macPixels)
    // A page without the injected entry point must not silently ignore the menu.
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        page.view.evaluateJavaScript("delete globalThis.macxtSetFonts", in: nil, in: .defaultClient) { _ in continuation.resume() }
    }
    page.setNextFonts(true)
    try await wait(serif, equals: "Times, serif")
    page.view.loadHTMLString(html, baseURL: nil)
    try await wait(serif, equals: "Times, serif")
    try await wait("document.readyState", equals: "complete")
    try await wait(serif, equals: "Times, serif")
    page.setNextFonts(false)
    try await wait(serif, equals: original)
}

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

@Test func webMessagesAreTakenWhenComplete() {
    func length(_ text: String, _ rest: [UInt8] = []) -> Int? { WebBrowserService.messageLength(Array(text.utf8) + rest) }
    #expect(length("") == nil)
    #expect(length("H") == 6 && length("S") == 5 && length("W") == 5 && length("V") == 4 && length("M") == 7 && length("K") == 7)
    #expect(length("B") == 1 && length("F") == 1 && length("R") == 1 && length("X") == 1 && length("A") == 1)
    #expect(length("T") == 2 && length("D") == 2)
    // The page's place: how many covers follow is the last of its twelve bytes.
    #expect(length("L", [UInt8](repeating: 0, count: 10)) == nil && length("L", [UInt8](repeating: 0, count: 10) + [3]) == 36)
    // An address: its length follows the letter.
    #expect(length("U") == nil && length("U", [0]) == nil && length("U", [0, 5]) == 8)
    // A file: name, then size; "none" has no data.
    #expect(length("P", [0, 3]) == nil && length("P", [0, 3, 1, 2, 3, 0, 1, 0, 0]) == 7 + 3 + 65_536)
    #expect(length("P", [0, 0, 0xFF, 0xFF, 0xFF, 0xFF]) == 7)
    // Anything else is not a browser talking.
    #expect(length("z") == 0 && length("G", [69, 84]) == 0)
}
@Test func webToolsImageMatchesGuestSource() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let image = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/MacXTTools.img")))
    // The tools disk's NeXT UFS partition starts at sector 96 (1024-byte sectors).
    let partition = 98_304, superblock = 98_304 + 8192
    func word(_ offset: Int) -> Int { Int(image[offset]) << 8 | Int(image[offset + 1]) }
    func long(_ offset: Int) -> Int { word(offset) << 16 | word(offset + 2) }
    try #require(long(superblock + 1372) == 0x011954)
    #expect(image[superblock + 209] == 1, "Tools floppy must be cleanly unmounted before packaging for read-only use")
    let blockSize = long(superblock + 48), fragmentSize = long(superblock + 52)
    let inodesPerGroup = long(superblock + 184), fragmentsPerGroup = long(superblock + 188)
    func contents(_ inode: Int) throws -> [UInt8] {
        let group = inode / inodesPerGroup
        let start = fragmentsPerGroup * group + long(superblock + 24) * (group & ~long(superblock + 28))
        let offset = partition + (start + long(superblock + 16)) * fragmentSize + (inode % inodesPerGroup) * 128
        let size = long(offset + 12)
        try #require(size <= (12 + blockSize / 4) * blockSize)
        var bytes: [UInt8] = []
        for index in 0..<((size + blockSize - 1) / blockSize) {
            let pointer: Int
            if index < 12 {
                pointer = offset + 40 + index * 4
            } else {
                let indirect = long(offset + 88)
                try #require(indirect > 0)
                pointer = partition + indirect * fragmentSize + (index - 12) * 4
            }
            try #require(pointer + 4 <= image.count)
            let fragment = long(pointer)
            let count = min(blockSize, size - bytes.count)
            if fragment == 0 {
                bytes += [UInt8](repeating: 0, count: count)
            } else {
                let address = partition + fragment * fragmentSize
                try #require(address + count <= image.count)
                bytes += image[address..<address + count]
            }
        }
        return bytes
    }
    func file(_ path: String) throws -> [UInt8] {
        var inode = 2
        for component in path.split(separator: "/") {
            let directory = try contents(inode)
            var offset = 0, found: Int?
            while offset + 8 <= directory.count {
                let record = Int(directory[offset + 4]) << 8 | Int(directory[offset + 5])
                let length = Int(directory[offset + 6]) << 8 | Int(directory[offset + 7])
                try #require(record >= 8 && offset + record <= directory.count && length <= record - 8)
                if String(decoding: directory[offset + 8..<offset + 8 + length], as: UTF8.self) == component {
                    found = directory[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
                    break
                }
                offset += record
            }
            inode = try #require(found)
        }
        return try contents(inode)
    }
    let source = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/WebBrowser/WebBrowser.m")))
    #expect(try file("Source/WebBrowser/WebBrowser.m") == source)
    for name in ["WebBrowser.iconheader", "WebBrowser.tiff"] {
        let asset = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/WebBrowser/\(name)")))
        #expect(try file("Source/WebBrowser/\(name)") == asset)
    }
    for name in ["SharedClipboard.m", "SharedClipboard.iconheader", "SharedClipboard.tiff", "ReadMe.txt"] {
        let asset = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/SharedClipboard/\(name)")))
        #expect(try file("Source/SharedClipboard/\(name)") == asset)
    }
    #expect(String(decoding: try file("SharedClipboard.app/SharedClipboard"), as: UTF8.self).contains("MacXTclp"))
    let executable = String(decoding: try file("WebBrowser.app/WebBrowser"), as: UTF8.self)
    // These selectors identify the guest that handles the host's scroll metrics/copy messages.
    #expect(executable.contains("scrollTop:height:view:"))
    #expect(executable.contains("shiftBy:"))
    #expect(executable.contains("copied:length:"))
    // And the one without a Colors menu: the page has the most colors the screen can show.
    #expect(!executable.contains("colors:"))
    #expect(!executable.contains("256 Colors"))
    #expect(executable.contains("fonts:"))
    #expect(executable.contains("Fonts"))
    let infoSource = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/SystemInfo/SystemInfo.m")))
    #expect(try file("Source/SystemInfo/SystemInfo.m") == infoSource)
    let infoBinary = try file("SystemInfo.app/SystemInfo")
    #expect(Array(infoBinary.prefix(4)) == [0xFE, 0xED, 0xFA, 0xCE])
    let infoExecutable = String(decoding: infoBinary, as: UTF8.self)
    #expect(infoExecutable.contains("MacXT System Info"))
    #expect(infoExecutable.contains("refresh:"))
    #expect(infoExecutable.contains("readSocket"))
    #expect(infoExecutable.contains("runBenchmark:"))
    #expect(!infoExecutable.contains("BENCH\n"))
    #expect(infoExecutable.contains("In-guest workload: %.3f guest seconds (median of 3)."))
    #expect(!infoExecutable.contains("Super Charger"))
    #expect(!infoExecutable.contains("MacXT-CPU-Benchmark"))
    #expect(!infoExecutable.contains("%dx"))
    #expect(!infoExecutable.contains("1x baseline"))
    for target in ["Boot (HOME)", "SSD (/pvdata)"] {
        #expect(infoExecutable.contains("\(target) read:"))
        #expect(infoExecutable.contains("\(target) write:"))
    }
    #expect(infoExecutable.contains("/dev/pv0"))
    #expect(infoExecutable.contains("10 MiB per disk"))
    #expect(infoExecutable.contains("cached + verified, host time"))
    #expect(infoExecutable.contains("fsync, host time"))
    #expect(infoExecutable.contains("--benchmark"))
    let infoIcon = try Data(contentsOf: root.appendingPathComponent("Guest/SystemInfo/SystemInfo.tiff"))
    #expect(try file("Source/SystemInfo/SystemInfo.tiff") == [UInt8](infoIcon))
    #expect(Data(infoBinary).range(of: infoIcon) != nil, "The System Info icon must be embedded in its executable")
    for name in ["ReadMe.txt", "MakeIcon.py", "SystemInfo.iconheader"] {
        let asset = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/SystemInfo/\(name)")))
        #expect(try file("Source/SystemInfo/\(name)") == asset)
        if name == "ReadMe.txt" { #expect(try file("SystemInfo.app/ReadMe.txt") == asset) }
    }
    let readme = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/WebBrowser/ReadMe.txt")))
    #expect(try file("ReadMe.txt") == readme)
    // The guest tools' GPL license goes with them and with their sources.
    let license = [UInt8](try Data(contentsOf: root.appendingPathComponent("Guest/LICENSE.txt")))
    for path in ["LICENSE.txt", "Source/LICENSE.txt", "Source/SystemInfo/LICENSE.txt", "SystemInfo.app/LICENSE.txt", "WebBrowser.app/LICENSE.txt"] {
        #expect(try file(path) == license, "\(path)")
    }
    #expect(executable.contains("AgentiLoop.ai") && executable.contains("OPENSTEP 4.2"))
    #expect(infoExecutable.contains("AgentiLoop.ai") && infoExecutable.contains("about:"))
}



@Test func webAddressesComeFromWhatIsTyped() {
    #expect(WebPage.address("example.com")?.absoluteString == "https://example.com")
    #expect(WebPage.address(" http://127.0.0.1:8080/a ")?.absoluteString == "http://127.0.0.1:8080/a")
    #expect(WebPage.address("next computer")?.absoluteString == "https://duckduckgo.com/lite/?q=next%20computer")
    #expect(WebPage.address("nextstep")?.absoluteString == "https://duckduckgo.com/lite/?q=nextstep")
    #expect(WebPage.address("about:blank")?.absoluteString == "about:blank")
    #expect(WebPage.address("   ") == nil)
}

/// The whole of the Mac's side with WebKit itself: a page is shown, clicked and typed
/// into as the machine's WebBrowser would. Skipped on a Mac with no display.
@MainActor @Test func webPageIsShownClickedAndTypedInto() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let service = WebBrowserService()
    final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var data: [UInt8] = []
        func append(_ more: Data) { lock.withLock { data += more } }
        var bytes: [UInt8] { lock.withLock { data } }
        func clear() { lock.withLock { data.removeAll() } }
    }
    let received = Received()
    service.opened(send: { received.append($0) }, close: {})
    defer { service.closed() }
    func message(_ letter: Unicode.Scalar, _ bytes: [UInt8] = []) { service.received(Data([UInt8(ascii: letter)] + bytes)) }
    func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    /// Waits for `text` among the messages, acknowledging each picture like the machine.
    ///
    /// The budget counts polls of 20 ms, not elapsed seconds. This test shares the main
    /// actor with the emulator's own tests, one of which runs for the better part of a
    /// minute; a deadline in real time expires while this loop is still waiting its turn,
    /// which failed the test for want of a page that had in fact arrived. A poll count
    /// expires only after the loop has actually looked that many times.
    func wait(for text: String, polls: Int = 1000) async -> Bool {
        let wanted = Array(text.utf8)
        for _ in 0..<polls {
            let bytes = received.bytes
            if bytes.last == UInt8(ascii: "e") { message("A") }
            if bytes.count >= wanted.count, (0...bytes.count - wanted.count).contains(where: { Array(bytes[$0..<$0 + wanted.count]) == wanted }) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }
    message("H", word(320) + word(200) + [2])
    let html = "<title>start</title><body style='margin:0'><button style='position:absolute;left:0;top:0;width:160px;height:100px' "
        + "onclick=\"document.title='clicked'\">b</button><input id='i' style='position:absolute;left:0;top:120px;width:300px;height:40px' "
        + "oninput=\"document.title='typed '+this.value\"></body>"
    let address = Array(("data:text/html," + (try #require(html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)))).utf8)
    message("U", word(address.count) + address)
    // The title comes as a "t" message, and the picture as rectangles.
    #expect(await wait(for: "t\0\u{5}start"))
    #expect(await wait(for: "e"))
    #expect(received.bytes.contains(UInt8(ascii: "r")))
    // A click on the button, then on the field and two keys.
    message("M", [1] + word(80) + word(50) + [1])
    message("M", [2] + word(80) + word(50) + [1])
    #expect(await wait(for: "t\0\u{7}clicked"))
    message("M", [1] + word(100) + word(140) + [1])
    message("M", [2] + word(100) + word(140) + [1])
    try await Task.sleep(nanoseconds: 300_000_000)
    for character in "ok".utf8 {
        message("K", [1, 0] + word(Int(character)) + word(0))
        message("K", [0, 0] + word(Int(character)) + word(0))
    }
    #expect(await wait(for: "t\0\u{8}typed ok"))
    // With the cursor in the field an arrow key moves it; elsewhere it scrolls the page.
    let tall = "<title>top</title><body onscroll=\"document.title='scrolled'\" style='margin:0'><div style='height:3000px'>x</div></body>"
    let next = Array(("data:text/html," + (try #require(tall.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)))).utf8)
    message("U", word(next.count) + next)
    #expect(await wait(for: "t\0\u{3}top"))
    // The title is known before the page is laid out; a key pressed before that scrolls
    // nothing, so the key is pressed until it does.
    var scrolled = false
    for _ in 0..<10 where !scrolled {
        message("K", [1, 1] + word(0xAF) + word(0))
        message("K", [0, 1] + word(0xAF) + word(0))
        scrolled = await wait(for: "t\0\u{8}scrolled", polls: 50)
    }
    #expect(scrolled)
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

/// The page as it is sent to the guest, before it is given the guest's colours.
@MainActor private func photograph(of page: GuestBrowserHost.WebPage) async -> [UInt8]? {
    let (width, height) = page.size
    return await withCheckedContinuation { done in
        page.snapshot { image in done.resume(returning: image.flatMap { GuestBrowserHost.WebPage.pixels(of: $0, width: width, height: height) }) }
    }
}

@MainActor @Test func webTextLosesItsSmoothing() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let page = WebPage(width: 300, height: 80)
    defer { page.close() }
    let html = "<body style='margin:4px;font:24px Helvetica'>Smoothing Wg</body>"
    page.go(to: "data:text/html," + (try #require(html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))))
    func shot() async -> [UInt8]? { await photograph(of: page) }
    /// The pixels of the text that are neither its ink nor its paper.
    func edges(_ rgba: [UInt8]) -> Int { stride(from: 0, to: rgba.count, by: 4).filter { rgba[$0] > 40 && rgba[$0] < 215 }.count }
    var rgba: [UInt8] = []
    for _ in 0..<100 where edges(rgba) == 0 {
        try await Task.sleep(nanoseconds: 50_000_000)
        rgba = await shot() ?? []
    }
    let counts = [100, 50, 0].map { edges($0 == 100 ? rgba : WebFrameEncoder.sharpened(rgba, width: 300, height: 80, smoothing: $0)) }
    print("WEB SMOOTHING gray pixels at 100, 50, 0 percent: \(counts)")
    #expect(counts[0] > 100 && counts[1] < counts[0] && counts[2] * 10 < counts[0])
}

@MainActor @Test func webOffscreenMenuAnimatesAndRenders() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let page = WebPage(width: 320, height: 200)
    defer { page.close() }
    let html = """
        <body style="margin:0;background:white">
        <button style="width:100px;height:50px" onclick="requestAnimationFrame(()=>{document.querySelector('div').style.display='block';document.title='opened'})">Menu</button>
        <div style="display:none;position:absolute;left:0;top:60px;width:320px;height:140px;background:#00ff00"></div>
        </body>
        """
    page.go(to: "data:text/html," + (try #require(html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))))
    for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(50))
        if !page.view.isLoading { break }
    }
    #expect(try await page.view.evaluateJavaScript("document.visibilityState") as? String == "visible")
    page.mouse(kind: 1, x: 50, y: 25, clicks: 1)
    page.mouse(kind: 2, x: 50, y: 25, clicks: 1)
    for _ in 0..<100 where page.view.title != "opened" { try await Task.sleep(for: .milliseconds(50)) }
    #expect(page.view.title == "opened")
    let pixels = try #require(await photograph(of: page))
    let center = (130 * 320 + 160) * 4
    #expect(Array(pixels[center..<center + 3]) == [0, 255, 0])
}

/// A pop-up menu of the page (a `select`) opens in the page, where the machine sees it and
/// clicks in it. WebKit's own is a menu of the Mac, at the edge of the Mac's screen.
@MainActor @Test func webSelectMenusOpenInThePage() async throws {
    guard !NSScreen.screens.isEmpty else { return }
    let page = WebPage(width: 320, height: 240)
    defer { page.close() }
    let html = """
        <body style="margin:0;background:white">
        <select style="position:absolute;left:10px;top:10px;width:140px;height:24px" onchange="document.title='chose '+this.value">
        <option value="all">All Regions</option><option value="ar">Argentina</option><option value="no" disabled>Nowhere</option><option value="be">Belgium</option>
        </select>
        <select id="long" style="position:absolute;left:170px;top:10px;width:120px;height:24px"></select>
        <script>for (let i = 0; i < 40; i++) document.getElementById('long').add(new Option('Row ' + i))</script>
        </body>
        """
    page.go(to: "data:text/html," + (try #require(html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))))
    for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(50))
        if !page.view.isLoading { break }
    }
    func click(_ x: Double, _ y: Double) {
        for kind in 0...2 { page.mouse(kind: kind, x: Int(x), y: Int(y), clicks: 1) }
    }
    /// A point in each row of the menu that is open in the page: x and y in turn.
    func rows() async throws -> [Double] {
        try await page.view.evaluateJavaScript("Array.from(document.querySelectorAll('macxt-option')).flatMap(row => { const box = row.getBoundingClientRect(); return [box.x + 4, box.y + box.height / 2] })") as? [Double] ?? []
    }
    func waitForRows(_ count: Int) async throws -> [Double] {
        var points = try await rows()
        for _ in 0..<60 where points.count != count * 2 {
            try await Task.sleep(for: .milliseconds(50))
            points = try await rows()
        }
        return points
    }
    func waitForTitle(_ title: String) async throws {
        for _ in 0..<60 where page.view.title != title { try await Task.sleep(for: .milliseconds(50)) }
    }
    click(80, 22)
    var points = try await waitForRows(4)
    try #require(points.count == 8)
    // It is in the picture the machine gets: the row of what is chosen now is dark, the next one white.
    try await Task.sleep(for: .milliseconds(200))
    let pixels = try #require(await photograph(of: page))
    func pixel(_ x: Double, _ y: Double) -> [UInt8] { Array(pixels[(Int(y) * 320 + Int(x)) * 4..<(Int(y) * 320 + Int(x)) * 4 + 3]) }
    #expect(pixel(points[0], points[1])[0] < 128)
    #expect(pixel(points[2], points[3]) == [255, 255, 255])
    // A click on a row chooses it and closes the menu.
    click(points[6], points[7])
    try await waitForTitle("chose be")
    #expect(page.view.title == "chose be")
    #expect(try await waitForRows(0).isEmpty)
    // A row that cannot be chosen is not.
    click(80, 22)
    points = try await waitForRows(4)
    try #require(points.count == 8)
    click(points[4], points[5])
    try await Task.sleep(for: .milliseconds(300))
    #expect(page.view.title == "chose be")
    // The up arrow goes to the row before, past the one that cannot be chosen; Escape closes the menu.
    page.key(down: true, set: 1, character: 0xAD, flags: 0)
    try await waitForTitle("chose ar")
    #expect(page.view.title == "chose ar")
    page.key(down: true, set: 0, character: 27, flags: 0)
    #expect(try await waitForRows(0).isEmpty)
    // A menu longer than its room: the machine's scroller scrolls it, and it stays open.
    click(230, 22)
    try #require(try await waitForRows(40).count == 80)
    let metrics = try #require(await withCheckedContinuation { continuation in page.scrollMetrics { continuation.resume(returning: $0) } })
    #expect(metrics.top == 0 && metrics.height > metrics.view && metrics.view < 240)
    page.scroll(kind: 1, value: 1)
    var top = 0
    for _ in 0..<60 where top == 0 {
        try await Task.sleep(for: .milliseconds(50))
        top = await withCheckedContinuation { continuation in page.scrollMetrics { continuation.resume(returning: $0?.top ?? 0) } }
    }
    #expect(top > 0)
    #expect(try await rows().count == 80)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_GITHUB_CHECK"] != nil))
func webGitHubMenuCheck() async throws {
    let page = WebPage(width: 800, height: 600)
    defer { page.close() }
    page.go(to: "https://github.com")
    for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(200))
        if !page.view.isLoading, page.view.url?.host == "github.com" { break }
    }
    try await Task.sleep(for: .seconds(3))
    let selector = "document.querySelector('[aria-label=\"Toggle navigation\"]')"
    let point = try #require(try await page.view.evaluateJavaScript("(()=>{const r=\(selector).getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()") as? [Double])
    for expanded in ["true", "false"] {
        page.mouse(kind: 0, x: Int(point[0]), y: Int(point[1]), clicks: 1)
        page.mouse(kind: 1, x: Int(point[0]), y: Int(point[1]), clicks: 1)
        page.mouse(kind: 2, x: Int(point[0]), y: Int(point[1]), clicks: 1)
        try await Task.sleep(for: .seconds(2))
        #expect(try await page.view.evaluateJavaScript("\(selector).getAttribute('aria-expanded')") as? String == expanded)
        let pixels = try #require(await photograph(of: page))
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 3200, bitsPerPixel: 32))
        let destination = try #require(bitmap.bitmapData)
        try pixels.withUnsafeBytes { bytes in
            let source = try #require(bytes.baseAddress)
            destination.update(from: source.assumingMemoryBound(to: UInt8.self), count: pixels.count)
        }
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/macxt-github-menu-\(expanded).png"))
        print("GITHUB MENU expanded=\(expanded) snapshot=/tmp/macxt-github-menu-\(expanded).png")
    }
}
