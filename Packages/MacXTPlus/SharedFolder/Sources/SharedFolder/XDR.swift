// Adapted from MacXTServices UserModeNetwork/XDR.swift at
// 6405dbf455c804f48f4340b57441d7aab8512552. RFC 1014 encoding.
// Copyright (c) 2026 AgentiLoop.ai, a Logos InkPen LLC company.
// MIT license: see THIRD_PARTY_NOTICES.md in MacXTPlus.
import Foundation

final class XDRWriter {
    private(set) var bytes: [UInt8] = []

    @discardableResult
    func long(_ value: UInt32) -> Self {
        withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        return self
    }

    @discardableResult
    func long(_ value: Int) -> Self { long(UInt32(truncatingIfNeeded: value)) }

    @discardableResult
    func opaque<C: Collection>(_ data: C) -> Self where C.Element == UInt8 {
        let count = data.count
        long(count)
        bytes.append(contentsOf: data)
        bytes.append(contentsOf: repeatElement(0, count: (4 - count % 4) % 4))
        return self
    }

    @discardableResult
    func string(_ text: String) -> Self { opaque(text.utf8) }

    @discardableResult
    func raw(_ data: [UInt8]) -> Self {
        bytes += data
        return self
    }
}

struct XDRReader {
    let bytes: ArraySlice<UInt8>
    var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    mutating func long() -> UInt32? {
        guard bytes.endIndex - position >= 4 else { return nil }
        defer { position += 4 }
        return bytes[position..<position + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func opaque(limit: Int = 4096) -> ArraySlice<UInt8>? {
        guard let length = long().map(Int.init), length <= limit, bytes.endIndex - position >= length else { return nil }
        let data = bytes[position..<position + length]
        position = min(bytes.endIndex, position + ((length + 3) & ~3))
        return data
    }

    mutating func fixed(_ length: Int) -> ArraySlice<UInt8>? {
        guard bytes.endIndex - position >= length else { return nil }
        defer { position += length }
        return bytes[position..<position + length]
    }
}
