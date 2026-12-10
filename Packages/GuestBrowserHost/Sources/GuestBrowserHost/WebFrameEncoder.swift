// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation

/// Turns pictures of a page into the messages that change the machine's copy into them.
public struct WebFrameEncoder {
    public enum Depth: UInt8, Sendable { case gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24 }

    public let width: Int
    public let height: Int
    public let depth: Depth
    /// The bytes of one row in the machine's format.
    public var rowBytes: Int { bytes(width) }
    /// The bytes of `pixels` pixels of a row (for gray, a multiple of four from its start).
    public func bytes(_ pixels: Int) -> Int {
        switch depth {
        case .gray: return (pixels + 3) / 4
        case .color256: return pixels
        case .color, .thousands: return pixels * 2
        case .trueColor: return pixels * 4
        }
    }
    // What the machine shows now, in its format; nil until the first picture.
    private var shown: [UInt8]?

    public init(width: Int, height: Int, depth: Depth) {
        self.width = width
        self.height = height
        self.depth = depth
    }

    // Ordered dithering keeps a still picture still: the same pixel always rounds the
    // same way, so only what the page changed is sent.
    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// The picture in the machine's format: two-bit gray, RGB332, RGBA4444,
    /// RGB565, or RGBA8888 with opaque alpha.
    /// `rgba` has `width` by `height` pixels of four bytes, top row first. `top` is how far
    /// the page is scrolled: the dithering goes with the page, so that a row scrolled
    /// elsewhere is still the same row.
    public func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: rowBytes * height)
        if depth == .trueColor {
            // As it is, without dithering: only the unused byte becomes opaque alpha.
            for index in stride(from: 0, to: width * height * 4, by: 4) {
                output[index] = rgba[index]
                output[index + 1] = rgba[index + 1]
                output[index + 2] = rgba[index + 2]
                output[index + 3] = 0xFF
            }
            return output
        }
        for y in 0..<height {
            var input = y * width * 4
            let row = y * rowBytes
            for x in 0..<width {
                let threshold = Self.bayer[((y + top) & 3) << 2 | x & 3]
                let r = Int(rgba[input]), g = Int(rgba[input + 1]), b = Int(rgba[input + 2])
                input += 4
                if depth == .gray {
                    // 0–255 to 0–3: 85 to a step, the threshold spread over one step.
                    let gray = (r * 77 + g * 151 + b * 28) >> 8
                    let level = min(3, (gray * 3 + threshold * 16 + 8) / 255)
                    output[row + x >> 2] |= UInt8(level) << UInt8(6 - (x & 3) * 2)
                } else if depth == .color256 || depth == .thousands {
                    func level(_ value: Int, _ maximum: Int) -> Int {
                        min(maximum, (value * maximum + threshold * 16 + 8) / 255)
                    }
                    if depth == .color256 {
                        output[row + x] = UInt8(level(r, 7) << 5 | level(g, 7) << 2 | level(b, 3))
                    } else {
                        let pixel = level(r, 31) << 11 | level(g, 63) << 5 | level(b, 31)
                        output[row + x * 2] = UInt8(pixel >> 8)
                        output[row + x * 2 + 1] = UInt8(pixel & 0xFF)
                    }
                } else {
                    // 0–255 to 0–15: 17 to a step.
                    func nibble(_ value: Int) -> Int { min(15, (value * 15 + threshold * 16 + 8) / 255) }
                    output[row + x * 2] = UInt8(nibble(r) << 4 | nibble(g))
                    output[row + x * 2 + 1] = UInt8(nibble(b) << 4 | 0x0F)
                }
            }
        }
        return output
    }

    /// The picture with only `smoothing` percent (0–99) of its antialiasing: each color
    /// of a pixel goes the rest of the way to whichever is nearer of the darkest and the
    /// lightest of it among the pixel and its eight neighbours, so the gray edges of
    /// letters turn into their ink or their paper.
    public static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        let pull = 100 - smoothing
        var output = rgba
        rgba.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer { output in
                for y in 0..<height {
                    let rows = max(0, y - 1)...min(height - 1, y + 1)
                    for x in 0..<width {
                        let columns = max(0, x - 1)...min(width - 1, x + 1)
                        for channel in 0..<3 {
                            var low = 255, high = 0
                            for ny in rows {
                                for nx in columns {
                                    let value = Int(input[(ny * width + nx) * 4 + channel])
                                    low = min(low, value)
                                    high = max(high, value)
                                }
                            }
                            let index = (y * width + x) * 4 + channel, value = Int(input[index])
                            let target = value - low < high - value ? low : high
                            output[index] = UInt8(value + (target - value) * pull / 100)
                        }
                    }
                }
            }
        }
        return output
    }

    /// Run-length coding of `data` in units of `unit` bytes: a count byte below 128
    /// is followed by that many units plus one as they are, one of 128 or more by a
    /// single unit to repeat that many times minus 126.
    public static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        var output: [UInt8] = []
        let count = data.count / unit, base = data.startIndex
        func same(_ a: Int, _ b: Int) -> Bool {
            for offset in 0..<unit where data[base + a * unit + offset] != data[base + b * unit + offset] { return false }
            return true
        }
        var index = 0
        while index < count {
            var run = 1
            while index + run < count, run < 129, same(index, index + run) { run += 1 }
            if run >= 2 {
                output.append(UInt8(run + 126))
                output += data[base + index * unit..<base + (index + 1) * unit]
                index += run
                continue
            }
            // Units as they are, up to the next run of three or more.
            var literal = 1
            while index + literal < count, literal < 128 {
                if index + literal + 2 < count, same(index + literal, index + literal + 1), same(index + literal, index + literal + 2) { break }
                literal += 1
            }
            output.append(UInt8(literal - 1))
            output += data[base + index * unit..<base + (index + literal) * unit]
            index += literal
        }
        return output
    }

    private static func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }

    /// The messages that turn what the machine shows into `picture` (in the machine's
    /// format), then "e"; empty when nothing changed. The picture then counts as shown.
    /// `scrolled` is how far the page moved down since the picture shown: when moving what
    /// the machine shows by that much ("c") leaves fewer rows to send, it is moved first.
    /// Changed rows go as bands of up to 48 rows, over gaps of up to 8 unchanged ones,
    /// each as narrow as its changes.
    public mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8] {
        let rowBytes = rowBytes, width = width, height = height
        // Pixels are compared in units of one (gray: of a byte, which is four pixels).
        let unitBytes = depth == .gray ? 1 : bytes(1), unitPixels = depth == .gray ? 4 : 1
        // Units of one pixel and of four (gray: of a byte) for the run-length coding.
        let units: [(UInt8, Int)] = depth == .gray ? [(UInt8(1), 1)] : [(UInt8(1), bytes(1)), (UInt8(2), bytes(4))]
        var output: [UInt8] = []
        picture.withUnsafeBufferPointer { new in
            guard let newBase = new.baseAddress else { return }
            (shown ?? []).withUnsafeBufferPointer { old in
                let known = shown != nil
                /// The row of what is shown that row `y` of the picture is compared with, moved by `shift`.
                func before(_ y: Int, _ shift: Int) -> UnsafePointer<UInt8>? {
                    let row = y + shift
                    return known && row >= 0 && row < height ? old.baseAddress.map { $0 + row * rowBytes } : nil
                }
                func changed(_ shift: Int) -> [Bool] {
                    (0..<height).map { y in before(y, shift).map { memcmp($0, newBase + y * rowBytes, rowBytes) != 0 } ?? true }
                }
                var shift = 0, rows = changed(0)
                if known, scrolled != 0, abs(scrolled) < height {
                    let moved = changed(scrolled)
                    if moved.filter({ $0 }).count < rows.filter({ $0 }).count { shift = scrolled; rows = moved }
                }
                if shift != 0 { output += [UInt8(ascii: "c")] + Self.word(shift & 0xFFFF) }
                var row = 0
                while row < height {
                    guard rows[row] else { row += 1; continue }
                    var end = row + 1, next = row + 1
                    while next < height, next - row < 48, next - end < 8 {
                        if rows[next] { end = next + 1 }
                        next += 1
                    }
                    // The units from the first changed to the last, over the band's rows.
                    let count = rowBytes / unitBytes
                    var left = count, right = 0
                    for y in row..<end {
                        let a = newBase + y * rowBytes
                        guard let b = before(y, shift) else { left = 0; right = count; break }
                        var x = 0
                        while x < left, memcmp(a + x * unitBytes, b + x * unitBytes, unitBytes) == 0 { x += 1 }
                        left = x
                        x = count
                        while x > right, memcmp(a + (x - 1) * unitBytes, b + (x - 1) * unitBytes, unitBytes) == 0 { x -= 1 }
                        right = x
                    }
                    if right > left {
                        let x = left * unitPixels, pixels = min(right * unitPixels, width) - x
                        let start = left * unitBytes, length = (right - left) * unitBytes
                        var raw: [UInt8] = []
                        raw.reserveCapacity(length * (end - row))
                        for y in row..<end { raw += new[y * rowBytes + start..<y * rowBytes + start + length] }
                        // Runs of single pixels suit flat color; runs of four pixels suit what
                        // the dithering made of a color between two the machine has.
                        var encoding: UInt8 = 0, data = raw
                        for (number, unit) in units where raw.count % unit == 0 {
                            let packed = Self.runLength(raw[...], unit: unit)
                            if packed.count < data.count { data = packed; encoding = number }
                        }
                        output += [UInt8(ascii: "r")] + Self.word(x) + Self.word(row) + Self.word(pixels) + Self.word(end - row)
                        output += [encoding] + Self.word(data.count >> 16) + Self.word(data.count & 0xFFFF) + data
                    }
                    row = end
                }
            }
        }
        shown = picture
        if !output.isEmpty { output.append(UInt8(ascii: "e")) }
        return output
    }

    /// Forgets what the machine shows, so that the next picture is sent whole.
    public mutating func invalidate() { shown = nil }
}
