// What the guest wants printed. From CLEANROOM_SPEC.md, 3.1.
// Manual: Adobe's PostScript Language Document Structuring Conventions, for "%!" and "%%Title:".

import Foundation

struct PrintJob: Sendable, Equatable {
    static let untitled = "NeXT PostScript"
    /// The largest document taken.
    static let maximumBytes = 32 << 20

    let data: Data
    let title: String
    var copies = 1

    /// Control-D ends a job on a serial line, and some programs send one in front, too.
    static func isPostScript(_ bytes: Data) -> Bool { bytes.drop { $0 == 0x04 }.starts(with: [0x25, 0x21]) }

    /// What to call it on the Mac. NeXTSTEP's programs name a document and its folder: "Letter  --  /me".
    /// Without a title, what the document calls itself near its beginning.
    var name: String {
        if title != Self.untitled {
            let document = title.components(separatedBy: "  --  ")[0].trimmingCharacters(in: .whitespaces)
            return document.isEmpty ? title : document
        }
        let start = data.prefix(4096)
        for line in start.split(whereSeparator: { $0 == 10 || $0 == 13 }) where line.starts(with: Array("%%Title:".utf8)) {
            let text = String(decoding: line.dropFirst(8), as: UTF8.self).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "()")))
            if !text.isEmpty, text != "atend" { return text }
        }
        return title
    }
}

/// How many of something may go on at once; the next is turned away, never kept waiting.
final class Slots: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int

    init(_ count: Int) { free = count }

    func take() -> Bool {
        lock.withLock {
            guard free > 0 else { return false }
            free -= 1
            return true
        }
    }

    func giveBack() { lock.withLock { free += 1 } }
}
