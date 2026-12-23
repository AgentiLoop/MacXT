// The guest's picture where the GPU reads it. From CLEANROOM_II.md, sections 4.1 and 4.3.
// Manual: none; Mac-side memory, no hardware modelled.
import Foundation
import Metal

public enum PictureFormat: UInt32, Sendable {
    case rgba, rgbx, rgb444, gray2
    public func rowBytes(width: Int) -> Int {
        switch self {
        case .rgba, .rgbx: return width * 4
        case .rgb444: return width * 2
        case .gray2: return (width + 3) / 4
        }
    }
}

/// A picture's shape, and where its rows lie in the bytes it comes in.
struct PictureLayout: Equatable {
    let format: PictureFormat
    let width: Int, height: Int
    /// From one row to the next, and what of that is the picture's.
    let stride: Int, row: Int

    /// Nil unless `byteCount` bytes hold all of it. Nothing need follow the last row's pixels.
    init?(_ format: PictureFormat, width: Int, height: Int, stride: Int, byteCount: Int) {
        guard width > 0, height > 0, stride > 0, width <= Int(UInt32.max), height <= Int(UInt32.max) else { return nil }
        row = format.rowBytes(width: width)
        guard stride >= row, byteCount >= row, height - 1 <= (byteCount - row) / stride else { return nil }
        (self.format, self.width, self.height, self.stride) = (format, width, height, stride)
    }

    var packedBytes: Int { row * height }
}

/// The picture in memory the processor writes and the GPU reads, its rows packed, without a copy or a
/// conversion between them.
///
/// A frame on its way must go on seeing the picture it was made with. So there are two
/// places, and a picture goes into one that no unfinished frame reads: mostly the very one that
/// is shown, and while that is being drawn from, the other. Each knows the last frame that
/// read it, and asks that whether it is done.
@MainActor
final class PictureMemory {
    private struct Place {
        let buffer: any MTLBuffer
        var reader: (any MTLCommandBuffer)?

        var isFree: Bool { reader.map { $0.status == .completed || $0.status == .error } ?? true }
    }

    private let device: any MTLDevice
    private var shown: Place
    private var other: Place?
    private(set) var layout: PictureLayout

    var buffer: any MTLBuffer { shown.buffer }

    /// A black picture; nil if there is no memory for it.
    init?(device: any MTLDevice, width: Int, height: Int) {
        let (pixels, tooMany) = width.multipliedReportingOverflow(by: height)
        guard !tooMany, pixels <= Int(UInt32.max) / 4,
              let layout = PictureLayout(.rgbx, width: width, height: height, stride: width * 4, byteCount: pixels * 4),
              let buffer = device.makeBuffer(length: layout.packedBytes, options: .storageModeShared) else { return nil }
        memset(buffer.contents(), 0, layout.packedBytes)
        (self.device, self.layout, shown) = (device, layout, Place(buffer: buffer))
    }

    /// Takes the picture in `bytes`, which are as many as `layout` was made for. False, and
    /// nothing is changed, if there is no memory for it.
    func take(_ bytes: UnsafeRawBufferPointer, _ layout: PictureLayout) -> Bool {
        guard layout.packedBytes <= Int(UInt32.max) else { return false }       // what the shader counts in
        func fits(_ place: Place) -> Bool { place.isFree && place.buffer.length >= layout.packedBytes }
        if !fits(shown) {
            if other.map(fits) != true {
                guard let buffer = device.makeBuffer(length: layout.packedBytes, options: .storageModeShared) else { return false }
                other = Place(buffer: buffer)
            }
            (shown, other) = (other!, shown)
        }
        shown.reader = nil
        let target = shown.buffer.contents(), row = layout.row
        // All of it: to look for the rows that differ takes as long as to copy them.
        if layout.stride == row {
            memcpy(target, bytes.baseAddress!, layout.packedBytes)
        } else {
            for line in 0..<layout.height { memcpy(target + line * row, bytes.baseAddress! + line * layout.stride, row) }
        }
        self.layout = layout
        return true
    }

    /// `frame` reads the picture as it is now.
    func isRead(by frame: any MTLCommandBuffer) { shown.reader = frame }
}
