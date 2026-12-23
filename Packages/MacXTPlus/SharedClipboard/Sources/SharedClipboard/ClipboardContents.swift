// What was copied, in the forms NeXTSTEP has for it, and on its way. From CLEANROOM_SPEC.md, 2.
// Manual: none; the messages are MacXT's own. The encoding is Foundation's NeXTSTEP string encoding.

import Foundation

/// Up to three forms of the same thing; empty: not in that form.
public struct ClipboardContents: Equatable, Sendable {
    /// In NeXTSTEP's encoding, lines ended by a line feed.
    var text: [UInt8] = []
    /// Rich Text as NeXTSTEP has it.
    var richText: [UInt8] = []
    /// A TIFF file.
    var picture: [UInt8] = []

    /// More than this of one form is not moved.
    static let largest = 16 << 20
    static let forms: [(letter: UInt8, form: WritableKeyPath<Self, [UInt8]> & Sendable)] = [
        (UInt8(ascii: "R"), \.richText), (UInt8(ascii: "I"), \.picture), (UInt8(ascii: "T"), \.text),
    ]

    var isEmpty: Bool { self == Self() }

    static func bytes(_ text: String) -> [UInt8] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacing(/[\r\u{2028}\u{2029}]/, with: "\n")
            .replacingOccurrences(of: "\0", with: "").precomposedStringWithCanonicalMapping
        return Array(lines.data(using: .nextstep, allowLossyConversion: true) ?? Data())
    }

    var string: String? { text.isEmpty ? nil : String(data: Data(text), encoding: .nextstep) }

    /// As sent: for each form a letter, its length in four bytes and itself, and an E.
    var items: Data {
        var data = Data()
        for (letter, form) in Self.forms where !self[keyPath: form].isEmpty && self[keyPath: form].count <= Self.largest {
            data.append(letter)
            withUnsafeBytes(of: UInt32(self[keyPath: form].count).bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: self[keyPath: form])
        }
        data.append(UInt8(ascii: "E"))
        return data
    }
}

/// Puts what the guest sends together, however it comes in pieces.
struct GuestMessages {
    enum Message: Equatable { case hello, taken, nothingNew, copied(ClipboardContents) }
    /// What was said is no message; whoever says it is not to be listened to.
    struct Nonsense: Error {}

    private var waiting = Data(), contents: ClipboardContents?

    mutating func add(_ data: Data) throws -> [Message] {
        waiting.append(data)
        var messages: [Message] = [], at = waiting.startIndex
        defer { waiting = Data(waiting[at...]) }
        while at < waiting.endIndex {
            let left = waiting.endIndex - at, letter = waiting[at]
            if var contents {
                if letter == UInt8(ascii: "E") {
                    messages.append(.copied(contents))
                    (self.contents, at) = (nil, at + 1)
                    continue
                }
                guard let form = ClipboardContents.forms.first(where: { $0.letter == letter })?.form else { throw Nonsense() }
                guard left >= 5 else { break }
                let length = waiting[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }
                guard length <= ClipboardContents.largest else { throw Nonsense() }
                guard left >= 5 + length else { break }
                contents[keyPath: form] = Array(waiting[at + 5..<at + 5 + length])
                self.contents = contents
                at += 5 + length
            } else {
                switch letter {
                case UInt8(ascii: "H"):
                    guard left >= 2 else { return messages }
                    messages.append(.hello)
                    at += 2                         // and its version
                case UInt8(ascii: "K"): messages.append(.taken); at += 1
                case UInt8(ascii: "N"): messages.append(.nothingNew); at += 1
                case UInt8(ascii: "C"): contents = ClipboardContents(); at += 1
                default: throw Nonsense()
                }
            }
        }
        return messages
    }
}
