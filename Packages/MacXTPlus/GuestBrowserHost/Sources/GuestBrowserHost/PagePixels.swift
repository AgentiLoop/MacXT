// Pixels of a page: from the Mac's to the guest's formats, and letters made sharper on the way.
// From CLEANROOM_II.md, section 4.6 ("converted", "sharpened").
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
//
// Everything here works on a row at a time by loops without a question or a table in them, so
// that the compiler does many pixels at once.

/// A picture reduced to the guest's colours by ordered dithering.
struct Dither {
    private static let bayer: [[UInt16]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    /// What is added to a column's values before they are divided, for each of the four rows.
    private let bias: [[UInt16]]

    init(width: Int) {
        bias = Self.bayer.map { row in (0..<width).map { row[$0 & 3] * 16 + 8 } }
    }

    /// `value` of 255 as a level of `top`, rounded up or down as `bias` has it. No more than
    /// `top`, since `bias` is less than 255. (The division is by 255, exact below 65,535.)
    @inline(__always) private static func level(_ value: UInt16, _ top: UInt16, _ bias: UInt16) -> UInt16 {
        let sum = value &* top &+ bias
        return (sum &+ 1 &+ sum >> 8) >> 8
    }

    /// A row of RGBX pixels, the `y`th of the page, in the guest's format.
    func convert(_ source: UnsafePointer<UInt8>, width: Int, row y: Int, to depth: WebFrameEncoder.Depth, _ target: UnsafeMutablePointer<UInt8>) {
        bias[y & 3].withUnsafeBufferPointer { bias in
            let bias = bias.baseAddress!
            @inline(__always) func red(_ x: Int, _ top: UInt16) -> UInt16 { Self.level(UInt16(source[x * 4]), top, bias[x]) }
            @inline(__always) func green(_ x: Int, _ top: UInt16) -> UInt16 { Self.level(UInt16(source[x * 4 + 1]), top, bias[x]) }
            @inline(__always) func blue(_ x: Int, _ top: UInt16) -> UInt16 { Self.level(UInt16(source[x * 4 + 2]), top, bias[x]) }
            switch depth {
            case .gray:
                @inline(__always) func gray(_ x: Int) -> UInt8 {
                    let light = UInt16(source[x * 4]) &* 77 &+ UInt16(source[x * 4 + 1]) &* 151 &+ UInt16(source[x * 4 + 2]) &* 28
                    return UInt8(truncatingIfNeeded: Self.level(light >> 8, 3, bias[x]))
                }
                for byte in 0..<width / 4 {
                    let x = byte * 4
                    target[byte] = gray(x) << 6 | gray(x + 1) << 4 | gray(x + 2) << 2 | gray(x + 3)
                }
                if width % 4 > 0 { target[width / 4] = (width & ~3..<width).reduce(0) { $0 | gray($1) << UInt8(6 - 2 * ($1 & 3)) } }
            case .color256:
                for x in 0..<width { target[x] = UInt8(truncatingIfNeeded: red(x, 7) << 5 | green(x, 7) << 2 | blue(x, 3)) }
            case .color:
                for x in 0..<width {
                    target[x * 2] = UInt8(truncatingIfNeeded: red(x, 15) << 4 | green(x, 15))
                    target[x * 2 + 1] = UInt8(truncatingIfNeeded: blue(x, 15) << 4 | 15)
                }
            case .thousands:
                for x in 0..<width {
                    let pixel = red(x, 31) << 11 | green(x, 63) << 5 | blue(x, 31)
                    target[x * 2] = UInt8(truncatingIfNeeded: pixel >> 8)
                    target[x * 2 + 1] = UInt8(truncatingIfNeeded: pixel)
                }
            case .trueColor:
                for x in 0..<width {
                    target[x * 4] = source[x * 4]
                    target[x * 4 + 1] = source[x * 4 + 1]
                    target[x * 4 + 2] = source[x * 4 + 2]
                    target[x * 4 + 3] = 255
                }
            }
        }
    }
}

/// Takes anti-aliasing away: every channel of a pixel goes toward the darkest or the lightest of
/// the nine around it, whichever is nearer.
///
/// The extremes are found across each row first and then down three of those, which gives the
/// same as looking at all nine.
enum Sharpener {
    /// `percent` of the way. `source` and `target` have `width` x `height` pixels of four bytes, of
    /// which the fourth is only copied.
    static func sharpen(_ source: UnsafePointer<UInt8>, _ target: UnsafeMutablePointer<UInt8>, width: Int, height: Int, percent: Int) {
        let row = width * 4, pull = UInt16(percent)
        // The extremes of three rows, taking turns.
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: row * 6) { memory in
            func low(_ y: Int) -> UnsafeMutablePointer<UInt8> { memory.baseAddress! + y % 3 * row }
            func high(_ y: Int) -> UnsafeMutablePointer<UInt8> { memory.baseAddress! + (y % 3 + 3) * row }
            across(source, low(0), high(0), width)
            for y in 0..<height {
                if y + 1 < height { across(source + (y + 1) * row, low(y + 1), high(y + 1), width) }
                let above = max(0, y - 1), below = min(height - 1, y + 1)
                move(source + y * row, target + y * row, row, pull, (low(above), low(y), low(below)), (high(above), high(y), high(below)))
            }
        }
    }

    /// The least and greatest of every byte and those of the pixels beside it.
    private static func across(_ source: UnsafePointer<UInt8>, _ low: UnsafeMutablePointer<UInt8>, _ high: UnsafeMutablePointer<UInt8>, _ width: Int) {
        let row = width * 4
        for at in 4..<max(4, row - 4) {
            low[at] = min(source[at - 4], source[at], source[at + 4])
            high[at] = max(source[at - 4], source[at], source[at + 4])
        }
        for x in Set([0, width - 1]) {
            let left = max(0, x - 1) * 4, right = min(width - 1, x + 1) * 4
            for channel in 0..<4 {
                let values = [source[left + channel], source[x * 4 + channel], source[right + channel]]
                low[x * 4 + channel] = values.min()!
                high[x * 4 + channel] = values.max()!
            }
        }
    }

    private typealias Rows = (UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt8>)

    private static func move(_ source: UnsafePointer<UInt8>, _ target: UnsafeMutablePointer<UInt8>, _ count: Int, _ pull: UInt16, _ low: Rows, _ high: Rows) {
        let (lowAbove, lowHere, lowBelow) = low, (highAbove, highHere, highBelow) = high
        for at in 0..<count {
            let value = source[at]
            let down = value &- min(lowAbove[at], lowHere[at], lowBelow[at])
            let up = max(highAbove[at], highHere[at], highBelow[at]) &- value
            // Down or up by a part of the way, rounded toward where it was.
            let step = UInt8(truncatingIfNeeded: UInt16(min(down, up)) &* pull / 100)
            target[at] = down < up ? value &- step : value &+ step
        }
        for x in 0..<count / 4 { target[x * 4 + 3] = source[x * 4 + 3] }
    }
}
