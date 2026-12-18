// Pictures of a page as the guest draws them: pixel formats, run-length coding, updates.
// From CLEANROOM_II.md, section 4.6.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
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

    /// Ordered dithering thresholds 0…15, four rows of four, row after row.
    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// `value` (0…255) reduced to 0…`top` with the dither threshold `t` deciding the rounding.
    @inline(__always)
    private static func quantize(_ value: Int, _ top: Int, _ t: Int) -> Int {
        min(top, (value * top + 16 * t + 8) / 255)
    }

    /// RGBX pixels in this encoder's format. `top` is the page's scroll position, so the
    /// dither pattern moves with the page rather than the window.
    ///
    /// One loop per depth over raw pointers: the depth is decided once per picture, not per pixel.
    public func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8] {
        let stride = rowBytes, (width, height, depth) = (self.width, self.height, self.depth)
        let total = stride * height
        precondition(rgba.count >= width * height * 4, "picture smaller than the encoder")
        guard total > 0, let source = rgba.baseAddress else { return [UInt8](repeating: 0, count: total) }
        return [UInt8](unsafeUninitializedCapacity: total) { out, made in
            guard let base = out.baseAddress else { return }
            if depth == .trueColor {
                base.initialize(from: source, count: total)
                base.withMemoryRebound(to: UInt32.self, capacity: total / 4) { pixels in
                    let opaque = UInt32(0xFF00_0000).littleEndian
                    for i in 0..<total / 4 { pixels[i] |= opaque }
                }
                made = total
                return
            }
            base.initialize(repeating: 0, count: total)
            Self.bayer.withUnsafeBufferPointer { bayer in
                for y in 0..<height {
                    let pattern = bayer.baseAddress! + ((y + top) & 3) * 4
                    let line = base + y * stride
                    var p = source + y * width * 4
                    switch depth {
                    case .trueColor: break
                    case .gray:
                        for x in 0..<width {
                            let level = Self.quantize((77 * Int(p[0]) + 151 * Int(p[1]) + 28 * Int(p[2])) >> 8, 3, pattern[x & 3])
                            line[x >> 2] |= UInt8(level << (6 - 2 * (x & 3)))
                            p += 4
                        }
                    case .color256:
                        for x in 0..<width {
                            let t = pattern[x & 3]
                            line[x] = UInt8(Self.quantize(Int(p[0]), 7, t) << 5 | Self.quantize(Int(p[1]), 7, t) << 2
                                            | Self.quantize(Int(p[2]), 3, t))
                            p += 4
                        }
                    case .thousands:
                        for x in 0..<width {
                            let t = pattern[x & 3]
                            let pixel = Self.quantize(Int(p[0]), 31, t) << 11 | Self.quantize(Int(p[1]), 63, t) << 5
                                | Self.quantize(Int(p[2]), 31, t)
                            line[2 * x] = UInt8(pixel >> 8)
                            line[2 * x + 1] = UInt8(pixel & 0xFF)
                            p += 4
                        }
                    case .color:
                        for x in 0..<width {
                            let t = pattern[x & 3]
                            line[2 * x] = UInt8(Self.quantize(Int(p[0]), 15, t) << 4 | Self.quantize(Int(p[1]), 15, t))
                            line[2 * x + 1] = UInt8(Self.quantize(Int(p[2]), 15, t) << 4 | 0xF)
                            p += 4
                        }
                    }
                }
            }
            made = total
        }
    }

    /// Pushes each colour channel toward the darker or lighter extreme of its 3×3
    /// neighbourhood, taking away `100 − smoothing` percent of anti-aliasing.
    ///
    /// The neighbourhood's extremes are found in two passes, across each row and then down
    /// three rows, which gives the same minimum and maximum as looking at all nine pixels.
    public static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        let pull = 100 - smoothing
        let count = width * height * 4
        guard width > 0, height > 0 else { return rgba }
        precondition(rgba.count >= count, "picture smaller than its size")
        var out = rgba
        // Only three horizontal-extrema rows are needed for each output row.
        let rowBytes = width * 4
        let scratchCount = min(height, 3) * rowBytes
        var across = (low: [UInt8](repeating: 0, count: scratchCount), high: [UInt8](repeating: 0, count: scratchCount))
        rgba.withUnsafeBufferPointer { source in
            across.low.withUnsafeMutableBufferPointer { low in
                across.high.withUnsafeMutableBufferPointer { high in
                    func fillRow(_ y: Int) {
                        let row = y * rowBytes, slot = (y % 3) * rowBytes
                        for x in 0..<width {
                            let left = row + max(0, x - 1) * 4, right = row + min(width - 1, x + 1) * 4, at = row + x * 4
                            for c in 0..<3 {
                                let (a, b, m) = (source[left + c], source[right + c], source[at + c])
                                low[slot + x * 4 + c] = min(a, b, m)
                                high[slot + x * 4 + c] = max(a, b, m)
                            }
                        }
                    }
                    fillRow(0)
                    out.withUnsafeMutableBufferPointer { out in
                        for y in 0..<height {
                            if y + 1 < height { fillRow(y + 1) }
                            let above = (max(0, y - 1) % 3) * rowBytes
                            let row = (y % 3) * rowBytes
                            let below = (min(height - 1, y + 1) % 3) * rowBytes
                            let outputRow = y * rowBytes
                            for i in 0..<rowBytes where i & 3 != 3 {
                                let lowest = Int(min(low[above + i], low[row + i], low[below + i]))
                                let highest = Int(max(high[above + i], high[row + i], high[below + i]))
                                let value = Int(source[outputRow + i])
                                let target = value - lowest < highest - value ? lowest : highest
                                out[outputRow + i] = UInt8(value + (target - value) * pull / 100)
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: Run-length coding

    /// PackBits-like coding of `unit`-byte units: a count below 128 introduces count + 1
    /// literal units, a count of 128 or more one unit repeated count − 126 times.
    ///
    /// Units are compared straight in memory; no slice is made per comparison.
    public static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        let units = data.count / unit
        guard units > 0 else { return [] }
        return data.withUnsafeBufferPointer { buffer in
            let bytes = buffer.baseAddress!
            let raw = UnsafeRawPointer(bytes)
            @inline(__always) func equal(_ i: Int, _ j: Int) -> Bool {
                let (a, b) = (i * unit, j * unit)
                switch unit {     // the encoder's units: one load each for 1, 2 and 4 bytes
                case 1: return bytes[a] == bytes[b]
                case 2: return raw.loadUnaligned(fromByteOffset: a, as: UInt16.self) == raw.loadUnaligned(fromByteOffset: b, as: UInt16.self)
                case 4: return raw.loadUnaligned(fromByteOffset: a, as: UInt32.self) == raw.loadUnaligned(fromByteOffset: b, as: UInt32.self)
                default: return memcmp(raw + a, raw + b, unit) == 0
                }
            }
            @inline(__always) func repeatsThrice(from i: Int) -> Bool { i + 2 < units && equal(i, i + 1) && equal(i, i + 2) }

            var out: [UInt8] = []
            out.reserveCapacity(units * unit + units / 64 + 2)
            var i = 0
            while i < units {
                var run = 1
                while i + run < units, run < 129, equal(i, i + run) { run += 1 }
                if run >= 2 {
                    out.append(UInt8(run + 126))
                    out.append(contentsOf: UnsafeBufferPointer(start: bytes + i * unit, count: unit))
                    i += run
                    continue
                }
                var literal = 1
                while i + literal < units, literal < 128, !repeatsThrice(from: i + literal) { literal += 1 }
                out.append(UInt8(literal - 1))
                out.append(contentsOf: UnsafeBufferPointer(start: bytes + i * unit, count: literal * unit))
                i += literal
            }
            return out
        }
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
            for y in row..<end where changed[y] {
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
