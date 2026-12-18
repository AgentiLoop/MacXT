// ATC DMA count-byte compatibility filter from CLEANROOM_II.md, section 4.5.
// Manual: none; a compatibility filter of MacXT's own ([compat]).
public struct ATCFrameCounts {
    public var enabled: Bool
    private enum Phase { case header, frames, passive }
    private var phase = Phase.header
    private var position = 0
    private var header: [UInt8] = []
    private var location = 0
    private var end = 0
    private var frameStart = 0
    private var frameSize = 0
    private var frameCount: UInt8 = 0
    private var presence = 0

    public init(enabled: Bool = true) { self.enabled = enabled }
    public mutating func restart() { self = Self(enabled: enabled) }

    public mutating func pass(_ byte: UInt8, sixteenBitWords: Bool) -> UInt8 {
        guard phase != .passive else { return byte }
        guard enabled && sixteenBitWords else { phase = .passive; return byte }
        defer { position += 1 }
        switch phase {
        case .passive: return byte
        case .header:
            header.append(byte)
            if header.count == 24 {
                location = field(4)
                let size = field(8)
                guard field(0) == 0x2E736E64, field(12) == 19, field(20) == 1,
                      (24...1024).contains(location), size >= 20, size < 0x7FFFFFFF else {
                    phase = .passive
                    return byte
                }
                end = location + size
            }
            if header.count > 24 && header.count == location + 20 {
                if field(location + 4) == 2 {
                    phase = .frames
                    frameStart = position + 1
                } else { phase = .passive }
                header.removeAll(keepingCapacity: false)
            }
            return byte
        case .frames:
            guard position < end else { phase = .passive; return byte }
            let offset = position - frameStart
            var output = byte
            if offset == 0 {
                frameCount = byte
                frameSize = 0
                presence = 0
                if byte == 0 { output = 255 }
            } else if offset == 1 {
                if byte > 16 { phase = .passive; return byte }
                if byte == 16 { frameSize = 2 }
            } else if (22...53).contains(offset) {
                presence += byte.nonzeroBitCount
                if offset == 53 { frameSize = 54 + 2 * ((presence + 3) / 4) }
            }
            if frameSize > 0 && offset == frameSize - 1 {
                if frameCount != 0 && Int(frameCount) != frameSize { phase = .passive }
                else { frameStart = position + 1 }
            }
            return output
        }
    }

    private func field(_ offset: Int) -> Int {
        header[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }
}
