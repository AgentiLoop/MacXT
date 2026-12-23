import Foundation
import os
import Testing
@testable import PostScriptPrinting

// No test here prints: what would run `lp` or Ghostscript is replaced.

private let page = Data("%!PS-Adobe-2.0\n%%Title: (A Page)\nshowpage\n".utf8)

private struct Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "prints-\(UUID().uuidString)")
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

/// What was handed to `lp`.
private final class Sent: Sendable {
    struct Call: Equatable { let file: Data, queue: String, title: String, isPDF: Bool }
    let calls = OSAllocatedUnfairLock<[Call]>(initialState: [])
    let fails = OSAllocatedUnfairLock(initialState: false)

    func printer(_ destination: PrintDestination, pdf: PDFMaker? = nil, speaksPostScript: Bool = true, onFailure: @escaping @Sendable (String) -> Void = { _ in }) -> GuestPrinter {
        GuestPrinter(destination, onFailure: onFailure, pdf: { pdf }, speaksPostScript: { _ in speaksPostScript }) { [self] file, queue, job, isPDF in
            if fails.withLock({ $0 }) { throw PrintFailure("lp failed (1)") }
            let data = try Data(contentsOf: file)
            calls.withLock { $0.append(Call(file: data, queue: queue, title: job.title, isPDF: isPDF)) }
        }
    }
}

private extension GuestPrinter {
    func take(_ job: PrintJob) async -> Bool { await withCheckedContinuation { answer in take(job) { answer.resume(returning: $0) } } }
}

/// A stand-in for Ghostscript: a script that writes its last argument's file to the output file.
private func maker(_ folder: Folder, _ script: String) throws -> PDFMaker {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let program = folder.url.appending(path: "maker")
    try Data(("#!/bin/sh\nfor a in \"$@\"; do case \"$a\" in -sOutputFile=*) out=\"${a#-sOutputFile=}\";; esac; in=\"$a\"; done\n" + script).utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    return PDFMaker(program: program)
}

@Test func jobsGoToTheChosenPrinter() async {
    let sent = Sent(), printer = sent.printer(.printer("Laser"))
    #expect(await printer.take(PrintJob(data: page, title: "One")))
    printer.destination = .printer("Other")
    #expect(await printer.take(PrintJob(data: page, title: "Two")))
    #expect(sent.calls.withLock { $0 } == [.init(file: page, queue: "Laser", title: "One", isPDF: false), .init(file: page, queue: "Other", title: "Two", isPDF: false)])
}

@Test func aPrinterWithoutPostScriptGetsPDF() async throws {
    let tools = Folder(), sent = Sent(), failures = OSAllocatedUnfairLock<[String]>(initialState: [])
    defer { tools.remove() }
    let printer = sent.printer(.printer("Ink"), pdf: try maker(tools, "(printf '%%PDF '; cat \"$in\") > \"$out\""), speaksPostScript: false)
    #expect(await printer.take(PrintJob(data: page, title: "One")))
    #expect(sent.calls.withLock { $0 } == [.init(file: Data("%PDF ".utf8) + page, queue: "Ink", title: "One", isPDF: true)])
    // Without a way to make PDF the printer would print the program's text on many pages: nothing is sent.
    let bare = sent.printer(.printer("Ink"), speaksPostScript: false) { words in failures.withLock { $0.append(words) } }
    #expect(await !bare.take(PrintJob(data: page, title: "One")))
    #expect(sent.calls.withLock { $0.count } == 1 && failures.withLock { $0.first?.contains("Ghostscript") } == true)
}

@Test func filesAreKeptUnderNamesOfTheirOwn() async throws {
    let folder = Folder(), tools = Folder()
    defer { folder.remove(); tools.remove() }
    let printer = Sent().printer(.folder(folder.url))
    for title in ["Letter  --  /me/Documents", "Letter", "../../etc/x:y", ".hidden", "a.ps", "NeXT PostScript", "  --  ", String(repeating: "n", count: 99)] {
        #expect(await printer.take(PrintJob(data: page, title: title)))
    }
    #expect(folder.names == ["--.ps", "-..-etc-x-y.ps", "A Page.ps", "Letter 2.ps", "Letter.ps", "a.ps", "hidden.ps", String(repeating: "n", count: 80) + ".ps"])
    #expect(try Data(contentsOf: folder.url.appending(path: "Letter 2.ps")) == page)
    // With Ghostscript they are PDF, or what came if that fails, says nothing or never ends.
    for (script, name) in [("cp \"$in\" \"$out\"", "P.pdf"), ("exit 1", "P.ps"), ("exit 0", "P 2.ps")] {
        let made = Sent().printer(.folder(folder.url), pdf: try maker(tools, script))
        #expect(await made.take(PrintJob(data: page, title: "P")))
        #expect(folder.names.contains(name), "\(name)")
    }
}

@Test func theGuestIsToldWhatBecameOfItsJobs() async {
    let folder = Folder(), sent = Sent(), failures = OSAllocatedUnfairLock<[String]>(initialState: [])
    defer { folder.remove() }
    let printer = sent.printer(.printer("Laser")) { words in failures.withLock { $0.append(words) } }
    #expect(printer.report == "MacXT prints to the Mac's printer Laser.\nNothing has been printed yet.\n")
    _ = await printer.take(PrintJob(data: page, title: "Caf\u{E9}", copies: 3))
    sent.fails.withLock { $0 = true }
    #expect(await !printer.take(PrintJob(data: page, title: "Lost")))
    #expect(printer.report == "MacXT prints to the Mac's printer Laser.\n2  Lost (1 KB)  FAILED: lp failed (1)\n1  Caf? (1 KB, 3 copies)  sent to Laser\n")
    #expect(failures.withLock { $0 } == ["\u{201C}Lost\u{201D} was not printed: lp failed (1)"])
    for _ in 0..<20 { _ = await printer.take(PrintJob(data: page, title: "More")) }
    #expect(printer.report.split(separator: "\n").count == 1 + GuestPrinter.remembered)
}

@Test func noMoreJobsWaitThanFit() {
    let gate = DispatchSemaphore(value: 0), answers = OSAllocatedUnfairLock<[Bool]>(initialState: []), all = DispatchGroup()
    let printer = GuestPrinter(.printer("Slow"), pdf: { nil }, speaksPostScript: { _ in true }) { _, _, _, _ in gate.wait() }
    for _ in 0..<6 {
        all.enter()
        printer.take(PrintJob(data: page, title: "x")) { yes in answers.withLock { $0.append(yes) }; all.leave() }
    }
    #expect(answers.withLock { $0 } == [false, false])
    for _ in 0..<4 { gate.signal() }
    #expect(all.wait(timeout: .now() + 10) == .success && answers.withLock { $0 } == [false, false, true, true, true, true])
}

/// With the others that receive jobs, one at a time: the limit is one for all connections.
extension PostScriptPrintingTests {
    @Test func aSlowPrinterIsNotAnsweredForTooEarly() {
        let replies = OSAllocatedUnfairLock<[UInt8]>(initialState: []), done = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(initialState: nil)
        func open(_ bytes: Data) -> LinePrinterDaemon {
            let daemon = LinePrinterDaemon(patience: 0.1) { _, answer in done.withLock { $0 = answer } }
            daemon.opened(send: { data in replies.withLock { $0 += data } }, close: { replies.withLock { $0.append(99) } })
            daemon.received(bytes)
            return daemon
        }
        var files = Data("\u{2}lp\n\u{3}\(page.count) d\n".utf8)
        files += page
        files += Data("\0\u{2}10 c\nHh\nPu\nod\n\n\0".utf8)
        let sending = open(files.dropLast(3))
        Thread.sleep(forTimeInterval: 0.3)
        #expect(replies.withLock { $0 } == [0, 0, 0, 0, 1, 99])
        sending.closed()
        replies.withLock { $0 = [] }
        let printing = open(files)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(replies.withLock { $0 } == [0, 0, 0, 0])
        done.withLock { $0 }?(true)
        Thread.sleep(forTimeInterval: 0.2)
        #expect(replies.withLock { $0 } == [0, 0, 0, 0, 0, 99])
        printing.closed()
    }

    @Test func theQueueIsReported() {
        var text = Data(), closed = false
        nonisolated(unsafe) let sink = { (data: Data) in text += data }
        nonisolated(unsafe) let end = { closed = true }
        let daemon = LinePrinterDaemon(report: { "Hello\n" }) { _, _ in }
        daemon.opened(send: { sink($0) }, close: { end() })
        daemon.received(Data("\u{3}Mac me\n".utf8))
        #expect(text == Data("Hello\n".utf8) && closed)
    }
}

@Test func destinationsAreKeptAsText() {
    for destination in [PrintDestination.printer("HP_1:2"), .folder(URL(fileURLWithPath: "/tmp/a b", isDirectory: true))] {
        #expect(PrintDestination(rawValue: destination.rawValue) == destination)
    }
    for text in ["", "printer", "printer:", "folder:", "x:y"] { #expect(PrintDestination(rawValue: text) == nil) }
}

/// Ghostscript itself, if it is there.
@Test(.enabled(if: PDFMaker.installed != nil)) func ghostscriptMakesPDFAndIsKeptInItsPlace() throws {
    let folder = Folder(), maker = try #require(PDFMaker.installed)
    defer { folder.remove() }
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let document = folder.url.appending(path: "job.ps"), pdf = folder.url.appending(path: "50% off.pdf"), other = folder.url.appending(path: "secret")
    try page.write(to: document)
    try maker.convert(document, to: pdf)
    #expect(try Data(contentsOf: pdf).starts(with: Data("%PDF-".utf8)))
    // A document is a program: it may not write where it likes.
    try Data("%!PS\n(\(other.path)) (w) file (x) writestring showpage\n".utf8).write(to: document)
    #expect(throws: PrintFailure.self) { try maker.convert(document, to: pdf) }
    #expect(!FileManager.default.fileExists(atPath: other.path))
}
