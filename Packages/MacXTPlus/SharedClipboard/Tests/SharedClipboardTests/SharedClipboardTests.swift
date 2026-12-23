import AppKit
import os
import Testing
import UserModeNetwork
@testable import SharedClipboard

/// The guest's program, as far as the Mac hears of it.
private final class Program {
    let sent = OSAllocatedUnfairLock(initialState: Data()), isClosed = OSAllocatedUnfairLock(initialState: false), service: any GuestService
    init(_ clipboard: GuestClipboard, hello: Bool = true) {
        service = clipboard.service()
        service.opened(send: { [sent] data in sent.withLock { $0.append(data) } }, close: { [isClosed] in isClosed.withLock { $0 = true } })
        if hello { say([0x48, 1]) }
    }
    func say(_ bytes: [UInt8]) { service.received(Data(bytes)) }
    /// What came since the last time.
    func heard() -> Data { sent.withLock { defer { $0 = Data() }; return $0 } }
}

@Test func contentsArriveHoweverTheyAreCut() throws {
    var contents = ClipboardContents()
    contents.text = ClipboardContents.bytes("Grüße\r\nx\ry")
    contents.richText = [1, 2, 3]
    contents.picture = [UInt8](repeating: 0x45, count: 5000)       // E, the letter that ends them
    #expect(contents.string == "Grüße\nx\ny")
    let bytes = Data([0x48, 1, 0x43]) + contents.items + Data("N".utf8)
    for size in [1, 2, 7, 4999, bytes.count] {
        var messages = GuestMessages(), got: [GuestMessages.Message] = []
        for start in stride(from: 0, to: bytes.count, by: size) { got += try messages.add(bytes[start..<min(bytes.count, start + size)]) }
        #expect(got == [.hello, .copied(contents), .nothingNew])
    }
    for nonsense in [Data("X".utf8), Data("CX".utf8), Data([0x43, 0x54, 0x7F, 0, 0, 0])] {
        var messages = GuestMessages()
        #expect(throws: GuestMessages.Nonsense.self) { try messages.add(nonsense) }
    }
}

@Test func onlyTheLastProgramIsTalkedTo() {
    let clipboard = GuestClipboard(), got = OSAllocatedUnfairLock(initialState: [ClipboardContents]())
    clipboard.onCopied { contents in got.withLock { $0.append(contents) } }
    var contents = ClipboardContents()
    contents.text = Array("a".utf8)
    // Offered before there is a program: it waits for one, that has said hello.
    clipboard.offer(contents)
    #expect(!clipboard.ask())
    let quiet = Program(clipboard, hello: false)
    #expect(quiet.heard() == GuestClipboard.greeting)
    let first = Program(clipboard)
    #expect(first.heard() == GuestClipboard.greeting + Data("PT\0\0\0\u{1}aE".utf8))
    // It never said that it has it, so the next one is told again; and none after that.
    let next = Program(clipboard)
    #expect(next.heard() == GuestClipboard.greeting + Data("PT\0\0\0\u{1}aE".utf8))
    next.say(Array("K".utf8))
    let second = Program(clipboard)
    #expect(first.heard() == Data("Q".utf8) && first.isClosed.withLock { $0 } && second.heard() == GuestClipboard.greeting)
    first.service.closed()
    // Asked once, however often, and only an answer to that is taken.
    second.say(Array("CT\0\0\0\u{1}zE".utf8))
    clipboard.ask()
    clipboard.ask()
    #expect(second.heard() == Data("G".utf8) && first.heard().isEmpty)
    second.say(Array("CT\0\0\0\u{1}aE".utf8))
    clipboard.ask()
    second.say(Array("N".utf8))
    #expect(got.withLock { $0 } == [contents])
    second.say(Array("?".utf8))
    #expect(second.isClosed.withLock { $0 } && !clipboard.ask())
}

@MainActor @Test func theNewerCopyWins() async throws {
    let board = NSPasteboard.withUniqueName(), clipboard = GuestClipboard(), exchange = ClipboardExchange(clipboard, isOn: true, board: board)
    defer { board.releaseGlobally() }
    let program = Program(clipboard)
    _ = program.heard()
    func copy(_ text: String, _ type: NSPasteboard.PasteboardType? = nil) { board.clearContents(); board.setString(text, forType: .string); if let type { board.setString("", forType: type) } }
    func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }
    func answer(_ text: String) { program.say(Array("CT\0\0\0".utf8) + [UInt8(text.utf8.count)] + Array(text.utf8) + [0x45]) }
    copy("mac")
    exchange.cameToFront()
    exchange.cameToFront()
    #expect(program.heard() == Data("PT\0\0\0\u{3}macE".utf8))
    // A copy in the guest comes back, and does not go there again.
    exchange.left()
    answer("next")
    try await settle()
    #expect(board.string(forType: .string) == "next" && program.heard() == Data("G".utf8))
    exchange.cameToFront()
    #expect(program.heard().isEmpty)
    // The web page in the guest's window wrote to the Mac's clipboard: the guest's copy after it still counts.
    copy("by the page")
    exchange.copyPressed()
    try await Task.sleep(for: .milliseconds(600))
    answer("later")
    try await settle()
    #expect(board.string(forType: .string) == "later")
    // But not what was copied on the Mac since it was asked.
    exchange.left()
    copy("newest")
    answer("older")
    try await settle()
    #expect(board.string(forType: .string) == "newest")
    _ = program.heard()
    // A password stays here, and so does everything while it is off.
    copy("password", NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    exchange.cameToFront()
    exchange.isOn = false
    copy("x")
    exchange.cameToFront()
    exchange.left()
    #expect(program.heard().isEmpty)
}

@Test func styledTextIsAsNeXTSTEPWritesIt() throws {
    let text = NSMutableAttributedString(string: "Ä {b}\\\nred", attributes: [.font: NSFont(name: "Times New Roman", size: 14)!])
    text.addAttributes([.font: NSFont(name: "Menlo-Bold", size: 10)!, .foregroundColor: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), .underlineStyle: 1], range: NSRange(location: 7, length: 3))
    let bytes = GuestRichText.encode(text)
    #expect(bytes.contains(0x85) && !bytes.contains { $0 > 0x85 })
    let back = try #require(NSAttributedString(rtf: Data(bytes), documentAttributes: nil))
    #expect(back.string == text.string)
    let first = back.attributes(at: 0, effectiveRange: nil), last = back.attributes(at: 8, effectiveRange: nil)
    #expect((first[.font] as? NSFont)?.familyName?.hasPrefix("Times") == true && (first[.font] as? NSFont)?.pointSize == 14 && first[.underlineStyle] == nil)
    let red = (last[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
    #expect((last[.font] as? NSFont)?.familyName == "Courier" && (last[.font] as? NSFont)?.pointSize == 10 && red.map { $0.redComponent > 0.9 && $0.greenComponent < 0.2 } == true)
}

@Test func aPictureIsATIFFOfThreeColorsOnWhite() throws {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for x in 0..<30 { for y in 0..<40 { rep.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
    rep.size = NSSize(width: 30, height: 20)        // a Retina picture
    let bytes = GuestPicture.encode(rep), back = try #require(NSBitmapImageRep(data: Data(bytes)))
    #expect(back.pixelsWide == 30 && back.pixelsHigh == 20 && back.samplesPerPixel == 3)
    let drawn = try #require(GuestPicture.decode(bytes)), left = try #require(drawn.colorAt(x: 5, y: 10)), right = try #require(drawn.colorAt(x: 25, y: 10))
    #expect(left.redComponent > 0.9 && left.greenComponent < 0.2 && right.greenComponent > 0.95 && right.blueComponent > 0.95)
}
