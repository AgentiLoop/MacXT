// File names on their way between the Mac and the NeXT. From CLEANROOM_SPEC.md, section 3.
// Manual: none; the encoding is Foundation's NeXTSTEP string encoding.

import Foundation

/// The Mac's names are Unicode, NeXTSTEP's are bytes in its own encoding. What that lacks is shown
/// by its number, as in "=4E2D=.txt", and understood when it comes back, so every name can be used.
enum GuestName {
    static let longest = 255

    static func bytes(_ name: String) -> [UInt8] {
        // The Mac may keep an accent apart from its letter.
        name.precomposedStringWithCanonicalMapping.unicodeScalars.flatMap { scalar in
            if scalar.isASCII { return [UInt8(scalar.value)] }
            return byte(scalar).map { [$0] } ?? Array("=\(String(scalar.value, radix: 16, uppercase: true))=".utf8)
        }
    }

    /// The NeXT's byte for a character, if it has one of its own.
    private static func byte(_ scalar: Unicode.Scalar) -> UInt8? {
        guard let data = String(scalar).data(using: .nextstep), data.count == 1 else { return nil }
        return data[0]
    }

    /// What `bytes` may be on the Mac, the likeliest first: numbers may stand for characters, or for
    /// themselves. Empty: such a name cannot be.
    static func names(_ bytes: some Collection<UInt8>) -> [String] {
        guard !bytes.isEmpty, !bytes.contains(0), let plain = String(data: Data(bytes), encoding: .nextstep), !plain.contains("/") else { return [] }
        let spelt = plain.replacing(/=([0-9A-F]{2,6})=/) { match in
            guard let scalar = UInt32(match.1, radix: 16).flatMap(Unicode.Scalar.init), !scalar.isASCII, byte(scalar) == nil else { return String(match.0) }
            return String(scalar)
        }
        return spelt == plain ? [plain] : [spelt, plain]
    }

    /// The Mac's own housekeeping, which NeXTSTEP is not shown.
    static func isHousekeeping(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == ".localized" || name == "Icon\r"
            || [".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems", ".DocumentRevisions-V100"].contains(name)
    }
}
