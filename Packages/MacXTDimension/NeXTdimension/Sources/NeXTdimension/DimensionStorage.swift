import Foundation

/// The board's two big memories. Copies of a `DimensionBoard` share one of these, so
/// snapshots of the board are cheap and all see the same bytes.
final class DimensionStorage: @unchecked Sendable {
    /// Main memory is addressed as four 16 MiB banks whether or not they are fitted.
    static let ramBytes = 4 * 16 << 20

    let vramBytes: Int
    let ram: UnsafeMutableRawPointer
    let vram: UnsafeMutableRawPointer

    init(vramBytes: Int) {
        self.vramBytes = vramBytes
        ram = Self.zeroedBlock(Self.ramBytes)
        vram = Self.zeroedBlock(vramBytes)
    }

    deinit {
        free(ram)
        free(vram)
    }

    private static func zeroedBlock(_ bytes: Int) -> UnsafeMutableRawPointer {
        guard let block = calloc(bytes, 1) else {
            fatalError("NeXTdimension: cannot allocate \(bytes) bytes of board memory")
        }
        return block
    }

    /// The visible picture as RGBA: each row starts a full video-memory row apart, a blanked
    /// display is black, and every pixel is opaque.
    static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8] {
        let shownBytes = screen.width * 4
        let strideBytes = DimensionBoard.rowPixels(screen) * 4
        let total = shownBytes * screen.height
        guard total > 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: total) { out, count in
            // Rows copied whole (or black when blanked), then each pixel's fourth byte raised.
            guard let first = out.baseAddress else { return }
            let base = UnsafeMutableRawPointer(first)
            if enabled {
                vram.withUnsafeBytes { source in
                    precondition((screen.height - 1) * strideBytes + shownBytes <= source.count, "video memory too small")
                    guard let from = source.baseAddress else { return }
                    for row in 0..<screen.height {
                        (base + row * shownBytes).copyMemory(from: from + row * strideBytes, byteCount: shownBytes)
                    }
                }
            } else {
                base.initializeMemory(as: UInt8.self, repeating: 0, count: total)
            }
            // Raised a whole pixel at a time (the alpha byte, the fourth, is the top byte of a
            // little-endian 32-bit word), which the compiler turns into wide vector ORs.
            let opaque = UInt32(0xFF00_0000).littleEndian
            first.withMemoryRebound(to: UInt32.self, capacity: total / 4) { words in
                for i in 0..<total / 4 { words[i] |= opaque }
            }
            count = total
        }
    }
}
