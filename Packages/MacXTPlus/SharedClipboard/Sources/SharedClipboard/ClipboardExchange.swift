// When what is copied goes from the Mac to the guest and back. From CLEANROOM_SPEC.md, 4.
// Manual: none; the two marks of private contents are those of nspasteboard.org.

import AppKit

/// The Mac's goes over when the guest's window comes to the front, and the guest's comes back after
/// its user pressed Command-C or Command-X, and when the window is left.
@MainActor
public final class ClipboardExchange {
    private static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { NSPasteboard.PasteboardType($0) }
    /// NeXTSTEP needs a moment to act on a key.
    static let copyTime = 0.4

    private let guest: GuestClipboard, board: NSPasteboard
    /// The Mac's clipboard as the guest has it, and as it was when the guest was asked.
    private var known: Int?, asked: Int?
    public var isOn: Bool { didSet { if !isOn { guest.forget() } } }

    public init(_ guest: GuestClipboard, isOn: Bool, board: NSPasteboard = .general) {
        (self.guest, self.isOn, self.board) = (guest, isOn, board)
        guest.onCopied { [weak self] contents in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(contents) } }
        }
    }

    public func cameToFront() {
        guard isOn, board.changeCount != known else { return }
        known = board.changeCount
        guard board.availableType(from: Self.secret) == nil else { return guest.forget() }
        let contents = self.contents()
        if !contents.isEmpty { guest.offer(contents) }
    }

    public func left() { ask() }

    /// Command-C or Command-X went to the guest.
    public func copyPressed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copyTime) { [weak self] in MainActor.assumeIsolated { self?.ask() } }
    }

    private func ask() {
        guard isOn else { return }
        asked = board.changeCount
        guest.ask()
    }

    private func contents() -> ClipboardContents {
        var contents = ClipboardContents()
        let styled = board.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        if let text = board.string(forType: .string) ?? styled?.string {
            contents.text = ClipboardContents.bytes(text)
            if let styled { contents.richText = GuestRichText.encode(styled) }
            // A copied file has its icon beside its name, a word processor's text a picture of itself.
            return contents
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard let picture = board.data(forType: type).flatMap(NSBitmapImageRep.init(data:)) else { continue }
            contents.picture = GuestPicture.encode(picture)
            break
        }
        return contents
    }

    private func take(_ contents: ClipboardContents) {
        // While the window is in front the guest's is the newer one, unless something was copied since it was asked.
        guard isOn, board.changeCount == asked else { return }
        let styled = contents.richText.isEmpty ? nil : NSAttributedString(rtf: Data(contents.richText), documentAttributes: nil)
        let picture = contents.picture.isEmpty ? nil : GuestPicture.decode(contents.picture)
        let text = contents.string ?? styled?.string
        guard text != nil || picture != nil else { return }
        board.clearContents()
        if let styled, let data = styled.rtf(from: NSRange(location: 0, length: styled.length)) { board.setData(data, forType: .rtf) }
        if let text { board.setString(text, forType: .string) }
        if let picture {
            for (type, data) in [(NSPasteboard.PasteboardType.png, picture.representation(using: .png, properties: [:])), (.tiff, picture.tiffRepresentation)] {
                if let data { board.setData(data, forType: type) }
            }
        }
        known = board.changeCount
    }
}
