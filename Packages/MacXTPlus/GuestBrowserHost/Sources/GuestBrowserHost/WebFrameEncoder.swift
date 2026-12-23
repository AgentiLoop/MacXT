// From one picture of a page to the next: what the guest has to be sent. From CLEANROOM_II.md,
// section 4.6. The pixels are PagePixels.swift's, the packing RunLength.swift's.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import Foundation

/// Turns snapshots of a web page into what the guest's WebBrowser draws: pixels in the
/// guest's format, and from one picture to the next only the rectangles that changed.
public struct WebFrameEncoder: Sendable {
    public enum Depth: UInt8, Sendable { case gray = 2, color256 = 8, color = 12, thousands = 16, trueColor = 24 }

    /// A picture as it was taken, and what else decides how the guest sees it.
    struct Photograph: Equatable, Sendable {
        let pixels: [UInt8]
        /// The page's scroll position: the dither pattern moves with the page, not the window.
        let top: Int
        /// Percent of the anti-aliasing that is kept.
        let smoothing: Int

        static func == (a: Self, b: Self) -> Bool {
            (a.top, a.smoothing, a.pixels.count) == (b.top, b.smoothing, b.pixels.count)
                && a.pixels.withUnsafeBytes { a in b.pixels.withUnsafeBytes { b in a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 } }
        }
    }

    public let width: Int
    public let height: Int
    public let depth: Depth
    /// The picture the guest has, in its own format; nil until the first update.
    private var shown: [UInt8]?
    /// What `shown` was made from, if it was made here.
    private var photographed: Photograph?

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

    public mutating func invalidate() { (shown, photographed) = (nil, nil) }

    // MARK: Pixels

    /// RGBX pixels in this encoder's format, of a page scrolled by `top`.
    public func converted(_ rgba: UnsafeBufferPointer<UInt8>, top: Int = 0) -> [UInt8] {
        let row = rowBytes
        precondition(rgba.count >= width * height * 4, "picture smaller than the encoder")
        return [UInt8](unsafeUninitializedCapacity: row * height) { target, count in
            count = row * height
            guard count > 0 else { return }
            let dither = Dither(width: width)
            for y in 0..<height {
                dither.convert(rgba.baseAddress! + y * width * 4, width: width, row: y + top, to: depth, target.baseAddress! + y * row)
            }
        }
    }

    /// Pushes each colour channel toward the darker or lighter extreme of its 3×3
    /// neighbourhood, taking away `100 − smoothing` percent of anti-aliasing.
    public static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        guard width > 0, height > 0 else { return rgba }
        let size = width * height * 4
        precondition(rgba.count >= size, "picture smaller than its size")
        return [UInt8](unsafeUninitializedCapacity: rgba.count) { target, count in
            rgba.withUnsafeBufferPointer { source in
                Sharpener.sharpen(source.baseAddress!, target.baseAddress!, width: width, height: height, percent: 100 - min(100, max(0, smoothing)))
                _ = UnsafeMutableBufferPointer(rebasing: target[size...]).initialize(from: source[size...])
            }
            count = rgba.count
        }
    }

    // MARK: Packing

    /// PackBits-like coding of `unit`-byte units: a count below 128 introduces count + 1
    /// literal units, a count of 128 or more one unit repeated count − 126 times.
    public static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        data.withUnsafeBytes { data in
            let coding = RunLength(data, unit: unit)
            return coding.coded(count: coding.codedCount)
        }
    }

    // MARK: Updates

    /// The update for a new photograph. A page is mostly looked at in vain: one that was taken
    /// already is not worked on again.
    mutating func update(to photograph: Photograph, scrolled: Int) -> [UInt8] {
        if photograph == photographed { return [] }
        let pixels = photograph.smoothing < 100
            ? Self.sharpened(photograph.pixels, width: width, height: height, smoothing: photograph.smoothing) : photograph.pixels
        let update = update(to: pixels.withUnsafeBufferPointer { converted($0, top: photograph.top) }, scrolled: scrolled)
        photographed = photograph
        return update
    }

    /// What the guest must be sent to show `picture` (in this format): an optional scroll,
    /// then rectangles of the changed bands, then "e". Empty if nothing changed.
    public mutating func update(to picture: [UInt8], scrolled: Int = 0) -> [UInt8] {
        precondition(picture.count >= rowBytes * height, "picture smaller than the encoder")
        photographed = nil
        defer { shown = picture }
        let grid = Grid(unit: depth == .gray ? 1 : bytes(1), pixels: depth == .gray ? 4 : 1, row: rowBytes, width: width, height: height)
        var output: [UInt8] = []
        picture.withUnsafeBytes { new in
            guard let shown else { return grid.write(grid.bands(where: { _ in true }).map { ($0, 0..<rowBytes) }, of: new, into: &output) }
            shown.withUnsafeBytes { old in
                var change = Change(new: new, old: old, shift: 0, grid: grid)
                if scrolled != 0, abs(scrolled) < height {
                    let moved = Change(new: new, old: old, shift: scrolled, grid: grid)
                    if moved.count < change.count {
                        change = moved
                        output.append(UInt8(ascii: "c"))
                        output.append(word: scrolled)
                    }
                }
                grid.write(grid.bands(where: { change.rows[$0] }).map { ($0, change.columns(of: $0)) }, of: new, into: &output)
            }
        }
        if !output.isEmpty { output.append(UInt8(ascii: "e")) }
        return output
    }
}

/// A picture as rows of the units it is compared and packed by.
private struct Grid {
    /// Bytes in a unit, and the pixels they are.
    let unit: Int, pixels: Int
    /// Bytes in a row.
    let row: Int
    let width: Int, height: Int

    /// Rows that belong together: from a changed one, no more than 48, to the last changed one
    /// that has another less than 8 rows before it.
    func bands(where changed: (Int) -> Bool) -> [Range<Int>] {
        var bands: [Range<Int>] = [], y = 0
        while y < height {
            guard changed(y) else { y += 1; continue }
            var end = y + 1, next = y + 1
            while next < height, next - y < 48, next - end < 8 {
                if changed(next) { end = next + 1 }
                next += 1
            }
            bands.append(y..<end)
            y = end
        }
        return bands
    }

    /// A rectangle for each band, of the bytes `columns` of its rows, packed the shortest way.
    func write(_ bands: [(rows: Range<Int>, columns: Range<Int>)], of picture: UnsafeRawBufferPointer, into output: inout [UInt8]) {
        var data: [UInt8] = []
        for (rows, columns) in bands where !columns.isEmpty {
            data.removeAll(keepingCapacity: true)
            for y in rows { data.append(contentsOf: picture[y * row + columns.lowerBound..<y * row + columns.upperBound]) }
            let x = columns.lowerBound / unit * pixels
            output.append(UInt8(ascii: "r"))
            output.append(word: x)
            output.append(word: rows.lowerBound)
            output.append(word: min(columns.upperBound / unit * pixels, width) - x)
            output.append(word: rows.count)
            data.withUnsafeBytes { data in
                // By pixels, and by four of them: a dithered area repeats after four.
                var best: (encoding: UInt8, count: Int, coding: RunLength?) = (0, data.count, nil)
                for (encoding, unit) in [(UInt8(1), unit), (2, unit * 4)] where data.count % unit == 0 && (encoding == 1 || pixels == 1) {
                    let coding = RunLength(data, unit: unit), count = coding.codedCount
                    if count < best.count { best = (encoding, count, coding) }
                }
                output.append(best.encoding)
                output.append(word: best.count >> 16)
                output.append(word: best.count)
                if let coding = best.coding { output += coding.coded(count: best.count) } else { output.append(contentsOf: data) }
            }
        }
    }
}

/// How a picture differs from the shown one moved up by `shift` rows.
private struct Change {
    let new: UnsafeRawBufferPointer, old: UnsafeRawBufferPointer
    let shift: Int
    let grid: Grid
    /// For each row whether it differs, or had nothing in its place.
    let rows: [Bool]
    let count: Int

    init(new: UnsafeRawBufferPointer, old: UnsafeRawBufferPointer, shift: Int, grid: Grid) {
        (self.new, self.old, self.shift, self.grid) = (new, old, shift, grid)
        rows = (0..<grid.height).map { y in
            guard (0..<grid.height).contains(y + shift) else { return true }
            guard grid.row > 0 else { return false }
            return memcmp(new.baseAddress! + y * grid.row, old.baseAddress! + (y + shift) * grid.row, grid.row) != 0
        }
        count = rows.reduce(0) { $0 + ($1 ? 1 : 0) }
    }

    /// The bytes of a row, whole units, in which any row of the band differs.
    func columns(of band: Range<Int>) -> Range<Int> {
        var first = grid.row, last = 0
        for y in band where rows[y] {
            guard (0..<grid.height).contains(y + shift) else { return 0..<grid.row }
            let a = new.baseAddress! + y * grid.row, b = old.baseAddress! + (y + shift) * grid.row
            // Only what lies outside the columns found so far can widen them.
            var at = 0
            while at < first, a.load(fromByteOffset: at, as: UInt8.self) == b.load(fromByteOffset: at, as: UInt8.self) { at += 1 }
            first = min(first, at)
            at = grid.row
            while at > last, a.load(fromByteOffset: at - 1, as: UInt8.self) == b.load(fromByteOffset: at - 1, as: UInt8.self) { at -= 1 }
            last = max(last, at)
        }
        return first < last ? first / grid.unit * grid.unit..<(last + grid.unit - 1) / grid.unit * grid.unit : 0..<0
    }
}

private extension [UInt8] {
    /// The low 16 bits, most significant byte first.
    mutating func append(word value: Int) {
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }
}
