// Legacy extraction from MacXT; see EXTRACTION.json.
/// The ATC Sound Fix, by Todd Bruss.
///
/// A compatibility filter, not hardware: it can change bytes that DMA carries from
/// memory to the DSP, which the real board passes through unchanged.
///
/// Each frame of an ATC-compressed sound starts with a byte count and an exponent.
/// NeXT's DSP decoder (SoundKit `atd_dsp/atd_spec.asm`, `process_spectrum`) reads the
/// two as one word, ends the sound when the word is $FF or less, that is when the count
/// is zero, and otherwise reads the frame by its exponent and presence bits. Some sounds
/// NeXT shipped, DarkForest's among them, have a zero count in every frame, so the
/// decoder plays nothing.
///
/// While `enabled`, a zero count reaches the DSP as $FF, which the decoder only compares
/// against $FF. The filter acts on a stream only if, after the DSP is started or reset,
/// it is carried in 16-bit words and begins with the header of a mono ATC sound (format
/// 19, compression method 2); only inside that sound's data; and only on bytes it has
/// located as frame starts. At the first frame that does not fit the format, or the end
/// of the data, it stops changing anything until the DSP is started again. Memory and
/// disks are not changed.
public struct ATCFrameCounts {
    public init(enabled: Bool = true) { self.enabled = enabled }

    public var enabled = true
    private enum State { case header, frames, passive }
    private var state = State.header
    private var header: [UInt8] = []
    private var position = 0
    private var dataEnd = 0
    private var frameStart = 0
    private var frameSize = 0
    private var presenceBits = 0
    private var count: UInt8 = 0

    /// A new stream: the DSP was started or reset.
    public mutating func restart() {
        self = ATCFrameCounts(enabled: enabled)
    }

    /// The byte to give the DSP for `byte`, the next one from memory.
    public mutating func pass(_ byte: UInt8, sixteenBitWords: Bool) -> UInt8 {
        defer { position += 1 }
        if !enabled || !sixteenBitWords { state = .passive }
        switch state {
        case .passive: return byte
        case .header:
            readHeader(byte)
            return byte
        case .frames:
            return frameByte(byte)
        }
    }

    private static func long(_ bytes: [UInt8], _ offset: Int) -> Int {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    private mutating func readHeader(_ byte: UInt8) {
        header.append(byte)
        if header.count == 24 {
            // magic, data location, data size, format, sampling rate, channels
            let location = Self.long(header, 4), size = Self.long(header, 8)
            guard Self.long(header, 0) == 0x2E73_6E64, Self.long(header, 12) == 19, Self.long(header, 20) == 1,
                  (24...1024).contains(location), size >= 20, size < 0x7FFF_FFFF else { state = .passive; return }
            dataEnd = location + size
        }
        // The compression subheader: original size, method, ...
        guard header.count > 24, header.count == Self.long(header, 4) + 20 else { return }
        guard Self.long(header, header.count - 16) == 2 else { state = .passive; return }
        state = .frames
        frameStart = header.count
        header = []
    }

    private mutating func frameByte(_ byte: UInt8) -> UInt8 {
        guard position < dataEnd else { state = .passive; return byte }
        let offset = position - frameStart
        var result = byte
        switch offset {
        case 0:
            count = byte
            if byte == 0 { result = 0xFF }
        case 1:
            if byte > 16 { state = .passive }
            if byte == 16 { frameSize = 2 }
        case 22...53:
            presenceBits += byte.nonzeroBitCount
            if offset == 53 { frameSize = 54 + 2 * ((presenceBits + 3) / 4) }
        default: break
        }
        if frameSize != 0 && offset == frameSize - 1 {
            // A count that is there must agree; otherwise this is not the format.
            if count != 0 && Int(count) != frameSize { state = .passive }
            frameStart = position + 1
            frameSize = 0
            presenceBits = 0
        }
        return result
    }
}
