// Sun's external data representation, as far as the servers here need it. From
// CLEANROOM_II.md, section 4.12.
// Manual: RFC 1014 (XDR).
import Foundation

// MARK: - XDR (RFC 1014)

/// Builds an XDR byte stream (calls chain): everything is a sequence of big-endian 32-bit units.
public final class XDRWriter {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    @discardableResult
    public func long(_ value: UInt32) -> Self {
        withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        return self
    }

    @discardableResult
    public func long(_ value: Int) -> Self { long(UInt32(truncatingIfNeeded: value)) }

    @discardableResult
    public func opaque<C: Collection>(_ data: C) -> Self where C.Element == UInt8 {
        let count = data.count
        long(count)
        bytes.append(contentsOf: data)
        bytes.append(contentsOf: repeatElement(0, count: (4 - count % 4) % 4))
        return self
    }

    @discardableResult
    public func string(_ text: String) -> Self { opaque(text.utf8) }

    @discardableResult
    func strings(_ list: [String]) -> Self {
        long(list.count)
        list.forEach { string($0) }
        return self
    }

    @discardableResult
    public func raw(_ data: [UInt8]) -> Self {
        bytes += data
        return self
    }
}

/// Takes an XDR byte stream apart; every read fails (nil) rather than run off the end.
public struct XDRReader {
    let bytes: ArraySlice<UInt8>
    var position: Int

    public init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    var rest: ArraySlice<UInt8> { bytes[position...] }

    public mutating func long() -> UInt32? {
        guard bytes.endIndex - position >= 4 else { return nil }
        defer { position += 4 }
        return bytes[position..<position + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// `limit`: more than that is not believed.
    public mutating func opaque(limit: Int = 4096) -> ArraySlice<UInt8>? {
        guard let length = long().map(Int.init), length <= limit, bytes.endIndex - position >= length else { return nil }
        let data = bytes[position..<position + length]
        position = min(bytes.endIndex, position + ((length + 3) & ~3))
        return data
    }

    /// Bytes of a length both sides know.
    public mutating func fixed(_ length: Int) -> ArraySlice<UInt8>? {
        guard bytes.endIndex - position >= length else { return nil }
        defer { position += length }
        return bytes[position..<position + length]
    }

    mutating func string() -> String? { opaque().map { String(decoding: $0, as: UTF8.self) } }
}
