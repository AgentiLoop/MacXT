// PDF from PostScript. macOS has not been able to do that since version 14, so a program the user
// may have installed does it: Ghostscript, which is no part of MacXT and which it can do without.
// From CLEANROOM_SPEC.md, 3.5.
// Manual: Ghostscript's own description of its command line.

import Foundation

struct PDFMaker: Sendable {
    let program: URL

    /// Where Homebrew, MacPorts and Ghostscript itself put it.
    static var installed: PDFMaker? {
        ["/opt/homebrew/bin/gs", "/usr/local/bin/gs", "/opt/local/bin/gs"]
            .first(where: FileManager.default.isExecutableFile).map { PDFMaker(program: URL(fileURLWithPath: $0)) }
    }

    /// The document may read and write nothing but itself and `pdf`: a PostScript document is a program.
    func arguments(from document: URL, to pdf: URL) -> [String] {
        ["-q", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pdfwrite", "-dAutoRotatePages=/None", "-sOutputFile=" + pdf.path.replacingOccurrences(of: "%", with: "%%"), "-f", document.path]
    }

    func convert(_ document: URL, to pdf: URL) throws {
        try Tool.run(program, arguments(from: document, to: pdf), patience: 120)
        guard (try? pdf.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 0 else { throw PrintFailure("no page came of the document") }
    }
}

struct PrintFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// A program run to its end, without a shell.
enum Tool {
    static func run(_ program: URL, _ arguments: [String], patience: TimeInterval) throws {
        let process = Process(), ended = DispatchSemaphore(value: 0), name = program.lastPathComponent
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        if ended.wait(timeout: .now() + patience) == .timedOut {
            process.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                ended.wait()
            }
            throw PrintFailure("\(name) took longer than \(Int(patience)) seconds")
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw PrintFailure("\(name) failed (\(process.terminationStatus))")
        }
    }
}
