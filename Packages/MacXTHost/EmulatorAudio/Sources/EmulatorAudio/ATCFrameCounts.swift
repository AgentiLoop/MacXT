// Clean-room ATC sound fix, written from CLEANROOM_SPEC.md only.
//
// Watches 16-bit sound DMA heading for the DSP. In an ATC-compressed .snd stream, a frame
// whose count byte is zero is sent to the DSP as $FF instead.

/// The 24-byte Sun/NeXT .snd header, read big-endian.
private struct SoundHeader {
    let location: Int
    let size: Int

    init?(_ b: [UInt8]) {
        func long(_ at: Int) -> Int { b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        guard long(0) == 0x2E73_6E64,      // ".snd"
              long(12) == 19,              // compressed
              long(20) == 1,               // mono
              (24...1024).contains(long(4)),
              long(8) >= 20, long(8) < 0x7FFF_FFFF
        else { return nil }
        location = long(4)
        size = long(8)
    }

    var end: Int { location + size }
    /// Header bytes collected before frames begin: the data location plus the
    /// 20-byte compression subheader.
    var preamble: Int { location + 20 }
}

/// One ATC frame being walked byte by byte.
private struct Frame {
    let start: Int
    var count: UInt8 = 0
    var presenceBits = 0
    /// Known once the exponent or the presence bytes have been seen.
    var size: Int?
}

public struct ATCFrameCounts {
    /// Where the filter is in the stream. The state of each stage lives in its own stored
    /// properties, so a byte changes them in place instead of rebuilding an enum payload.
    private enum Stage {
        case header, frames, passive
    }

    public var enabled: Bool
    private var stage = Stage.header
    private var position = 0
    /// The header bytes collected so far, and the header once its 24 bytes are in.
    private var headerBytes: [UInt8] = []
    private var header: SoundHeader?
    /// The stream position where frames stop, and the frame being walked.
    private var end = 0
    private var frame = Frame(start: 0)

    public init(enabled: Bool = true) {
        self.enabled = enabled
    }

    public mutating func restart() {
        self = ATCFrameCounts(enabled: enabled)
    }

    public mutating func pass(_ byte: UInt8, sixteenBitWords: Bool) -> UInt8 {
        // Only restart can leave the passive stage; its stream position is no longer used.
        guard stage != .passive else { return byte }
        guard enabled, sixteenBitWords else { stage = .passive; return byte }
        defer { position += 1 }
        switch stage {
        case .passive:
            return byte
        case .header:
            headerBytes.append(byte)
            readHeader()
            return byte
        case .frames:
            guard position < end else { stage = .passive; return byte }
            return step(byte)
        }
    }

    private mutating func readHeader() {
        if headerBytes.count == 24 {
            header = SoundHeader(headerBytes)
            if header == nil { stage = .passive }
            return
        }
        guard let known = header, headerBytes.count > 24, headerBytes.count == known.preamble else { return }
        let method = headerBytes[(headerBytes.count - 16)...].prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard method == 2 else { stage = .passive; return }
        stage = .frames
        end = known.end
        frame = Frame(start: position + 1)
    }

    /// Advance through one byte of a frame; may switch to passive or begin the next frame.
    private mutating func step(_ byte: UInt8) -> UInt8 {
        let offset = position - frame.start
        var result = byte
        switch offset {
        case 0:
            frame.count = byte
            if byte == 0 { result = 0xFF }
        case 1:
            if byte > 16 { stage = .passive; return byte }
            if byte == 16 { frame.size = 2 }
        case 22...53:
            frame.presenceBits += byte.nonzeroBitCount
            if offset == 53 { frame.size = 54 + 2 * ((frame.presenceBits + 3) / 4) }
        default:
            break
        }
        if let size = frame.size, offset == size - 1 {
            if frame.count != 0 && Int(frame.count) != size { stage = .passive; return result }
            frame = Frame(start: position + 1)
        }
        return result
    }
}
