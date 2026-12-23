// Where the guest's print jobs go on the Mac: to one of its printers, or into a folder. From
// CLEANROOM_SPEC.md, 3.4.
// Manual: Apple's Core Printing (PMPrinter), lp(1).

import ApplicationServices
import Foundation

public enum PrintDestination: Hashable, Sendable, RawRepresentable, Codable {
    /// A print queue of the Mac's, by the name `lp` knows it by.
    case printer(String)
    case folder(URL)

    public init?(rawValue: String) {
        let words = rawValue.split(separator: ":", maxSplits: 1).map(String.init)
        guard words.count == 2, !words[1].isEmpty else { return nil }
        switch words[0] {
        case "printer": self = .printer(words[1])
        case "folder": self = .folder(URL(fileURLWithPath: words[1], isDirectory: true))
        default: return nil
        }
    }

    public var rawValue: String {
        switch self {
        case let .printer(queue): "printer:" + queue
        case let .folder(url): "folder:" + url.path
        }
    }

    /// Where jobs go when nobody has said: the queue MacXT asked its users to make before there was
    /// a choice, if it is there, and else a folder. A printer is never used unasked.
    public static var usual: PrintDestination {
        MacPrinter.all().contains { $0.queue == traditionalQueue } ? .printer(traditionalQueue) : .folder(usualFolder)
    }

    public static let traditionalQueue = "HP_Color_Laser_PS"
    public static let usualFolder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/NeXT Prints", directoryHint: .isDirectory)
}

/// A printer the Mac has.
public struct MacPrinter: Identifiable, Hashable, Sendable {
    public let queue: String, name: String
    /// It understands PostScript itself; any other needs PDF.
    public let speaksPostScript: Bool
    public var id: String { queue }
    /// Whether what NeXTSTEP prints can come out of it.
    public var canPrint: Bool { speaksPostScript || PDFMaker.installed != nil }

    public static func all() -> [MacPrinter] {
        var list: Unmanaged<CFArray>?
        guard PMServerCreatePrinterList(nil, &list) == noErr, let printers = list?.takeRetainedValue() else { return [] }
        return (0..<CFArrayGetCount(printers)).compactMap { index -> MacPrinter? in
            guard let entry = CFArrayGetValueAtIndex(printers, index) else { return nil }
            let printer = OpaquePointer(entry)
            guard let queue = PMPrinterGetID(printer) as String? else { return nil }
            return MacPrinter(queue: queue, name: PMPrinterGetName(printer) as String? ?? queue,
                              // The queue MacXT asked for was to be a PostScript printer's, whatever it says.
                              speaksPostScript: PMPrinterIsPostScriptCapable(printer) || queue == PrintDestination.traditionalQueue)
        }
    }
}
