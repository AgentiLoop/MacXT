// The printer daemon's side of one connection, as a value: bytes go in, and what is to be done
// comes out. No socket, no thread and no time in it. From CLEANROOM_SPEC.md, 3.2.
// Manual: RFC 1179 (the line printer daemon protocol), sections 5 to 7. Which of it is taken, and
//   the limits, are MacXT's own ([compat]).

import Foundation

struct LineDaemonDialogue {
    enum Action: Equatable {
        /// One byte: 0 for yes, 1 for no.
        case reply(Bool)
        /// The guest asks what is in the queue.
        case report
        /// Answer when it is known whether the job was taken, and hang up.
        case print(PrintJob)
        case hangUp
    }

    enum FileKind { case control, data }

    private struct Upload {
        let kind: FileKind
        let name: String
        var missing: Int
        var bytes = Data()
    }

    private enum Phase { case command, subcommand, file, over }

    static let longestLine = 1024, largestControlFile = 65_536
    private static let nameBytes = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._".utf8)

    let queues: Set<String>
    private var phase = Phase.command
    private var line: [UInt8] = []
    /// Kept beside the phase, not in it, so that its bytes grow in place.
    private var upload: Upload?
    private var control: Data?
    private var document: (name: String, bytes: Data)?

    init(queues: Set<String>) { self.queues = queues }
    /// One that takes nothing.
    init(over: Void) { (queues, phase) = ([], .over) }

    /// Takes what the guest sent. `admit` is asked once, when it wants to send a job.
    mutating func take(_ data: Data, admit: () -> Bool) -> [Action] {
        var actions: [Action] = [], rest = data[...]
        while let byte = rest.first, phase != .over {
            if phase == .file {
                let count = min(rest.count, upload!.missing)
                if count > 0 {
                    upload!.bytes.append(rest.prefix(count))
                    upload!.missing -= count
                    rest.removeFirst(count)
                } else {
                    rest.removeFirst()
                    actions += fileArrived(endingWith: byte)
                }
                continue
            }
            rest.removeFirst()
            if byte != 0x0A {
                if line.count == Self.longestLine { actions += refuse() } else { line.append(byte) }
                continue
            }
            let whole = line
            line.removeAll(keepingCapacity: true)
            actions += phase == .command ? command(whole, admit) : subcommand(whole)
        }
        return actions
    }

    private mutating func end(_ actions: [Action]) -> [Action] {
        (phase, upload, control, document) = (.over, nil, nil, nil)
        return actions
    }

    private mutating func refuse() -> [Action] { end([.reply(false), .hangUp]) }

    /// The number a line begins with, and its text, which has to be ASCII.
    private static func parts(_ line: [UInt8]) -> (code: UInt8, text: String)? {
        guard let code = line.first, line.dropFirst().allSatisfy({ $0 < 0x80 }) else { return nil }
        return (code, String(decoding: line.dropFirst(), as: UTF8.self))
    }

    // MARK: Lines

    private mutating func command(_ line: [UInt8], _ admit: () -> Bool) -> [Action] {
        guard let (code, text) = Self.parts(line) else { return refuse() }
        let words = text.split { $0 == " " || $0 == "\t" }
        guard let queue = words.first, queues.contains(String(queue)) else { return refuse() }
        switch code {
        case 1:                             // print what waits: nothing ever does
            return end([.reply(true), .hangUp])
        case 2:
            guard words.count == 1, admit() else { return refuse() }
            phase = .subcommand
            return [.reply(true)]
        case 3, 4:                          // what is in the queue, briefly or at length
            return end([.report, .hangUp])
        default:
            return refuse()
        }
    }

    private mutating func subcommand(_ line: [UInt8]) -> [Action] {
        guard let (code, text) = Self.parts(line) else { return refuse() }
        switch code {
        case 1 where text.isEmpty:          // forget what was sent
            (control, document) = (nil, nil)
        case 2, 3:
            guard let announced = file(code == 2 ? .control : .data, text) else { return refuse() }
            (phase, upload) = (.file, announced)
        default:
            return refuse()
        }
        return [.reply(true)]
    }

    /// "SIZE NAME". The name only serves to tell files apart; it never names one of the Mac's.
    private func file(_ kind: FileKind, _ text: String) -> Upload? {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2, kind == .control ? control == nil : document == nil,
              !words[0].isEmpty, words[0].utf8.allSatisfy({ 0x30...0x39 ~= $0 }), let size = Int(words[0]),
              1...(kind == .control ? Self.largestControlFile : PrintJob.maximumBytes) ~= size,
              1...255 ~= words[1].utf8.count, words[1].utf8.allSatisfy(Self.nameBytes.contains),
              words[1] != ".", words[1] != ".." else { return nil }
        return Upload(kind: kind, name: String(words[1]), missing: size)
    }

    // MARK: Files

    private mutating func fileArrived(endingWith byte: UInt8) -> [Action] {
        guard byte == 0, let file = upload else { return refuse() }
        (phase, upload) = (.subcommand, nil)
        switch file.kind {
        case .control:
            control = file.bytes
        case .data:
            // One Control-D may stand in front here.
            guard PrintJob.isPostScript(file.bytes), file.bytes.prefix(2) != Data([4, 4]) else { return refuse() }
            document = (file.name, file.bytes)
        }
        guard let control, let document else { return [.reply(true)] }
        guard let job = Self.job(control, document.name, document.bytes) else { return refuse() }
        return end([.print(job)])
    }

    /// The control file: a letter and its text on each line. It says who prints what, how often.
    private static func job(_ control: Data, _ name: String, _ document: Data) -> PrintJob? {
        guard control.last == 0x0A else { return nil }
        var title = PrintJob.untitled, copies = 0, hasHost = false, hasUser = false
        for line in control.split(separator: 0x0A) {
            guard line.allSatisfy({ 32...126 ~= $0 }) else { return nil }
            let text = String(decoding: line.dropFirst(), as: UTF8.self)
            switch line.first! {
            case UInt8(ascii: "H"): hasHost = hasHost || !text.isEmpty
            case UInt8(ascii: "P"): hasUser = hasUser || !text.isEmpty
            case UInt8(ascii: "J"): title = String(text.prefix(99))
            case UInt8(ascii: "f"), UInt8(ascii: "l"), UInt8(ascii: "o"):
                guard text == name else { return nil }
                copies += 1
            case UInt8(ascii: "a")...UInt8(ascii: "z"): return nil      // a format that is not PostScript's
            default: break
            }
        }
        guard hasHost, hasUser, 1...99 ~= copies else { return nil }
        return PrintJob(data: document, title: title, copies: copies)
    }
}
