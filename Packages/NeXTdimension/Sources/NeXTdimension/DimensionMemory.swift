// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation

/// A NeXTdimension board's main memory (four banks 16 MiB apart, whatever is in them)
/// and its video memory: two blocks, allocated once and addressed directly, as these
/// are read and written for nearly every instruction the board's processor executes.
final class DimensionMemory: @unchecked Sendable {
    static let ramBytes = 64 << 20
    /// 4 MiB on NeXT's board; more for a bigger screen (`DimensionBoard.videoMemoryBytes`).
    let vramBytes: Int
    let ram: UnsafeMutableRawPointer
    let vram: UnsafeMutableRawPointer

    init(vramBytes: Int) {
        self.vramBytes = vramBytes
        // Zero, and no page of it is taken from the Mac before the guest writes to it.
        guard let ram = calloc(Self.ramBytes, 1) else {
            fatalError("Cannot allocate NeXTdimension RAM")
        }
        guard let vram = calloc(vramBytes, 1) else {
            free(ram)
            fatalError("Cannot allocate NeXTdimension video memory")
        }
        self.ram = ram
        self.vram = vram
    }

    deinit {
        free(ram)
        free(vram)
    }

    /// The RGBA picture of a copy of video memory: 32 bits a pixel, red first, in rows
    /// of which the screen's width is shown (of 1152 pixels the first 1120, on NeXT's
    /// own screen). Black while the board
    /// blanks its display.
    static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8] {
        let width = screen.width, height = screen.height, videoRowPixels = DimensionBoard.rowPixels(screen)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { output in
            guard let outputBase = output.baseAddress else { return }
            vram.withUnsafeBytes { source in
                for y in 0..<height {
                    let row = outputBase + y * width * 4
                    if enabled, let sourceBase = source.baseAddress {
                        row.copyMemory(from: sourceBase + y * videoRowPixels * 4, byteCount: width * 4)
                    }
                    let alpha = row.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width { alpha[x * 4 + 3] = 255 }
                }
            }
        }
        return pixels
    }
}
