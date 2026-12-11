import Foundation

/// Turns snapshots of a web page into what the guest's WebBrowser draws: pixels in the
/// guest's format, and from one picture to the next only the rectangles that changed.
public struct WebFrameEncoder {
    public enum Depth: UInt8, Sendable { case gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24 }

    public let width: Int
    public let height: Int
    public let depth: Depth
    /// The picture the guest has, in its own format; nil until the first update.
    private var shown: [UInt8]?

    public init(width: Int, height: Int, depth: Depth) {
        (self.width, self.height, self.depth) = (width, height, depth)
    }

    public var rowBytes: Int { bytes(width) }

    /// Bytes taken by `pixels` pixels in this format (gray packs four to a byte).
    public func bytes(_ pixels: Int) -> Int {
        switch depth {
        case .gray: (pixels + 3) / 4
        case .color256: pixels
        case .color, .thousands: pixels * 2
        case .trueColor: pixels * 4
        }
    }

    public mutating func invalidate() { shown = nil }

    // MARK: Pixel formats

    /// Ordered dithering thresholds 0…15, four rows of four.
    private static let bayer: [[Int]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    /// `value` (0…255) reduced to 0…`top` with the dither threshold `t` deciding the rounding.
    @inline(__always)
    private static func quantize(_ value: Int, _ top: Int, _ t: Int) -> Int {
        min(top, (value * top + 16 * t + 8) / 255)
    }

    /// RGBX pixels in this encoder's format. `top` is the page's scroll position, so the
    /// dither pattern moves with the page rather than the window.
    public func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: rowBytes * height)
        let stride = rowBytes
        for y in 0..<height {
            let pattern = Self.bayer[(y + top) & 3]
            let line = y * stride
            for x in 0..<width {
                let p = (y * width + x) * 4
                let (r, g, b) = (Int(rgba[p]), Int(rgba[p + 1]), Int(rgba[p + 2]))
                let t = pattern[x & 3]
                switch depth {
                case .trueColor:
                    out.replaceSubrange(line + x * 4..<line + x * 4 + 4, with: [rgba[p], rgba[p + 1], rgba[p + 2], 0xFF])
                case .gray:
                    let level = Self.quantize((77 * r + 151 * g + 28 * b) >> 8, 3, t)
                    out[line + x / 4] |= UInt8(level << (6 - 2 * (x & 3)))
                case .color256:
                    out[line + x] = UInt8(Self.quantize(r, 7, t) << 5 | Self.quantize(g, 7, t) << 2 | Self.quantize(b, 3, t))
                case .thousands:
                    let pixel = Self.quantize(r, 31, t) << 11 | Self.quantize(g, 63, t) << 5 | Self.quantize(b, 31, t)
                    out[line + 2 * x] = UInt8(pixel >> 8)
                    out[line + 2 * x + 1] = UInt8(pixel & 0xFF)
                case .color:
                    out[line + 2 * x] = UInt8(Self.quantize(r, 15, t) << 4 | Self.quantize(g, 15, t))
                    out[line + 2 * x + 1] = UInt8(Self.quantize(b, 15, t) << 4 | 0xF)
                }
            }
        }
        return out
    }

    /// Pushes each colour channel toward the darker or lighter extreme of its 3×3
    /// neighbourhood, taking away `100 − smoothing` percent of anti-aliasing.
    public static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        let pull = 100 - smoothing
        var out = rgba
        for y in 0..<height {
            let ys = max(0, y - 1)...min(height - 1, y + 1)
            for x in 0..<width {
                let xs = max(0, x - 1)...min(width - 1, x + 1)
                for channel in 0..<3 {
                    var low = 255, high = 0
                    for ny in ys {
                        for nx in xs {
                            let v = Int(rgba[(ny * width + nx) * 4 + channel])
                            low = min(low, v)
                            high = max(high, v)
                        }
                    }
                    let at = (y * width + x) * 4 + channel, value = Int(rgba[at])
                    let target = value - low < high - value ? low : high
                    out[at] = UInt8(value + (target - value) * pull / 100)
                }
            }
        }
        return out
    }

    // MARK: Run-length coding

    /// PackBits-like coding of `unit`-byte units: a count below 128 introduces count + 1
    /// literal units, a count of 128 or more one unit repeated count − 126 times.
    public static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        let units = data.count / unit
        let base = data.startIndex
        func at(_ i: Int) -> ArraySlice<UInt8> { data[base + i * unit..<base + (i + 1) * unit] }
        func equal(_ i: Int, _ j: Int) -> Bool { at(i).elementsEqual(at(j)) }
        func repeatsThrice(from i: Int) -> Bool { i + 2 < units && equal(i, i + 1) && equal(i, i + 2) }

        var out: [UInt8] = []
        var i = 0
        while i < units {
            var run = 1
            while i + run < units, run < 129, equal(i, i + run) { run += 1 }
            if run >= 2 {
                out.append(UInt8(run + 126))
                out += at(i)
                i += run
                continue
            }
            var literal = 1
            while i + literal < units, literal < 128, !repeatsThrice(from: i + literal) { literal += 1 }
            out.append(UInt8(literal - 1))
            out += data[base + i * unit..<base + (i + literal) * unit]
            i += literal
        }
        return out
    }

    // MARK: Updates

    private static func word(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    private static func long(_ v: Int) -> [UInt8] { word(v >> 16) + word(v) }

    /// What the guest must be sent to show `picture` (in this format): an optional scroll,
    /// then rectangles of the changed bands, then "e". Empty if nothing changed.
    public mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8] {
        let stride = rowBytes
        let unitBytes = depth == .gray ? 1 : bytes(1), unitPixels = depth == .gray ? 4 : 1
        let unitsPerRow = stride / unitBytes
        let onePixel: Int = bytes(1), fourPixels: Int = bytes(4)
        // Run-length candidates: by pixel (by byte for gray), then by four pixels.
        var choices: [(encoding: UInt8, unit: Int)] = [(encoding: UInt8(1), unit: depth == .gray ? 1 : onePixel)]
        if depth != .gray { choices.append((encoding: UInt8(2), unit: fourPixels)) }
        let old = shown

        /// The shown row a picture row is compared with, if any.
        func counterpart(_ y: Int, _ shift: Int) -> Int? {
            guard old != nil, (0..<height).contains(y + shift) else { return nil }
            return y + shift
        }
        func rowsEqual(_ y: Int, _ other: Int) -> Bool {
            guard let old else { return false }
            return picture.withUnsafeBytes { new in
                old.withUnsafeBytes { was in
                    guard let n = new.baseAddress, let w = was.baseAddress else { return new.count == was.count }
                    return memcmp(n + y * stride, w + other * stride, stride) == 0
                }
            }
        }
        /// First and one-past-last differing unit of two rows; nil when they are equal.
        /// Scans bytes from both ends instead of comparing every unit as a slice.
        func differingUnits(_ a: Int, _ b: Int) -> (first: Int, last: Int)? {
            guard let old else { return (0, unitsPerRow) }
            let span = unitsPerRow * unitBytes
            return picture.withUnsafeBufferPointer { new in
                old.withUnsafeBufferPointer { was in
                    var low = 0
                    while low < span, new[a + low] == was[b + low] { low += 1 }
                    guard low < span else { return nil }
                    var high = span - 1
                    while new[a + high] == was[b + high] { high -= 1 }
                    return (low / unitBytes, high / unitBytes + 1)
                }
            }
        }
        func changes(_ shift: Int) -> [Bool] {
            (0..<height).map { y in counterpart(y, shift).map { !rowsEqual(y, $0) } ?? true }
        }

        var out: [UInt8] = []
        var shift = 0, changed = changes(0)
        if old != nil, scrolled != 0, abs(scrolled) < height {
            let moved = changes(scrolled)
            if moved.filter({ $0 }).count < changed.filter({ $0 }).count { (shift, changed) = (scrolled, moved) }
        }
        if shift != 0 { out += [UInt8(ascii: "c")] + Self.word(shift) }

        var row = 0
        while row < height {
            guard changed[row] else { row += 1; continue }
            var end = row + 1
            var next = row + 1
            while next < height, next - row < 48, next - end < 8 {
                if changed[next] { end = next + 1 }
                next += 1
            }
            // Columns: from the first unit that differs in any row to the end of the last one.
            var left = unitsPerRow, right = 0
            for y in row..<end {
                guard let other = counterpart(y, shift) else { left = 0; right = unitsPerRow; break }
                if let units = differingUnits(y * stride, other * stride) {
                    left = min(left, units.first)
                    right = max(right, units.last)
                }
            }
            if right > left {
                let x = left * unitPixels, w = min(right * unitPixels, width) - x
                var raw: [UInt8] = []
                for y in row..<end { raw += picture[y * stride + left * unitBytes..<y * stride + right * unitBytes] }
                var best: (encoding: UInt8, data: [UInt8]) = (0, raw)
                for (encoding, unit) in choices where raw.count % unit == 0 {
                    let packed = Self.runLength(raw[...], unit: unit)
                    if packed.count < best.data.count { best = (encoding, packed) }
                }
                out += [UInt8(ascii: "r")] + Self.word(x) + Self.word(row) + Self.word(w) + Self.word(end - row)
                out += [best.encoding] + Self.long(best.data.count) + best.data
            }
            row = end
        }
        shown = picture
        if !out.isEmpty { out.append(UInt8(ascii: "e")) }
        return out
    }
}
