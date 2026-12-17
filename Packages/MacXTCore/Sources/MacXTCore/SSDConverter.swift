import AppKit
import CryptoKit
import Darwin

/// Converts only known kernels; all filesystem writes are confined to a new folder.
enum SSDConverter {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Pair: Sendable {
        let ssd: URL
        let bootstrap: URL
    }

    // Native m68k code compiled from Guest/PVBlock/root.c. Kernel addresses are
    // relocated below; no NeXT kernel bytes are distributed with the application.
    private static let strategy = Data(base64Encoded:
        "TlYAAEjnPiAkbgAIJioAFCoqACAgKgAk0IAoAAaEAAABQCVDAChKuQAAAS5mHEh4AEAvPEAAAABh/////8YjwAAAAS5QT2cAAMogeQAAAS4gEAyATVhCRGYAALhKqgAkbQAAsOjDBclmAACoIBICgAQAABB8ELyAZwAAmEqDZ3YvBS85AAAAAGH/////diQAUE9nfujCBclmeAKAAAAf/yI8AAAgAJKAtoFkAiIDIHkAAAEuIUQAGCFCABwhQQAgcAIIKgAAAANnAnABIUAAJCB5AAABLiAoAChmNiAoACyygGYuloHagSABfAnsqNiAJUMAKGaKMCoAAgJAAQFmHCB5AAABLnwDIUYAJCAoAChnCjV8AAUAHHwEjZIvCmH////+4EzuBHz/6E5eTnU=")!

    static func patchedKernel(_ original: Data) throws -> Data {
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        let supported = [
            "f1c68dcb7e99e71c7ada5b1ca733b238b90ed337e8fb9512161e2a7120090ddb", // NeXTSTEP 3.3
            "9330f78076fe5074a04914369aa9d0923e6115c979f5b0144f18a7b0e71fb3a3", // OPENSTEP 4.2
        ]
        guard supported.contains(hash) else {
            throw Failure(message: "This kernel is not supported by the SSD converter. The original HD has not been changed.")
        }
        func word(_ data: Data, _ offset: Int) -> Int {
            data[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        }
        func put(_ data: inout Data, _ offset: Int, _ value: Int) {
            let v = UInt32(truncatingIfNeeded: value)
            for n in 0..<4 { data[offset + n] = UInt8(truncatingIfNeeded: v >> (24 - n * 8)) }
        }
        // The hash gate above makes these Mach-O offsets and relocations exact,
        // rather than an optimistic parser for arbitrary guest executables.
        var commands: [(kind: Int, offset: Int)] = []
        var at = 28
        for _ in 0..<word(original, 16) {
            commands.append((word(original, at), at))
            at += word(original, at + 4)
        }
        let segments = commands.filter { $0.kind == 1 }
        guard let dataCommand = segments.first(where: {
            original[$0.offset + 8..<$0.offset + 14] == Data("__DATA".utf8)
        })?.offset, let symbolsCommand = commands.first(where: { $0.kind == 2 })?.offset else {
            throw Failure(message: "The kernel has no data segment or symbol table.")
        }
        let base = segments.map { word(original, $0.offset + 24) + word(original, $0.offset + 28) }.max()!
        let symbolOffset = word(original, symbolsCommand + 8)
        let stringOffset = word(original, symbolsCommand + 16)
        var symbols: [String: Int] = [:]
        for i in 0..<word(original, symbolsCommand + 12) {
            let record = symbolOffset + i * 12
            guard original[record + 4] & 0x0e == 0x0e else { continue }
            let start = stringOffset + word(original, record)
            let end = original[start...].firstIndex(of: 0)!
            symbols[String(decoding: original[start..<end], as: UTF8.self)] = word(original, record + 8)
        }
        func symbol(_ name: String) throws -> Int {
            guard let value = symbols[name] else { throw Failure(message: "Kernel symbol missing: \(name)") }
            return value
        }
        let bss = (base + strategy.count + 3) & ~3
        var code = strategy
        for offset in [40, 64, 76, 176, 210, 258] { put(&code, offset, bss) }
        put(&code, 132, try symbol("_kernel_pmap"))
        for (offset, name) in [(58, "_map_addr"), (138, "_pmap_extract"), (288, "_biodone")] {
            put(&code, offset, try symbol(name) - base - offset)
        }
        let vm = word(original, dataCommand + 24)
        let fileOffset = word(original, dataCommand + 32)
        let fileSize = word(original, dataCommand + 36)
        let newSize = bss + 4 - vm
        let extra = newSize - fileSize
        let insert = fileOffset + fileSize
        let entry = fileOffset + (try symbol("_bdevsw")) - vm + 6 * 24 + 8
        guard word(original, entry) == (try symbol("_sdstrategy")), extra > 0 else {
            throw Failure(message: "The kernel disk strategy does not match the supported layout.")
        }
        var result = original
        result.insert(contentsOf: repeatElement(UInt8(0), count: extra), at: insert)
        for field in [8, 16] { put(&result, symbolsCommand + field, word(original, symbolsCommand + field) + extra) }
        put(&result, dataCommand + 28, newSize)
        put(&result, dataCommand + 36, newSize)
        result.replaceSubrange(fileOffset + base - vm..<fileOffset + base - vm + code.count, with: code)
        put(&result, entry, base)
        return result
    }

    static func convert(source: URL, folder: URL, helper: URL? = DiskFirstAid.helper) throws -> Pair {
        guard let helper else { throw Failure(message: "The nextufs helper is missing. Use a complete MacXT.app bundle.") }
        let source = source.resolvingSymlinksInPath()
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var before = stat()
        guard fstat(input.fileDescriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_nlink == 1, before.st_size > 0, before.st_size < 2_147_483_648 else {
            throw Failure(message: "Choose a regular HD image smaller than 2 GiB, without hard links.")
        }
        guard flock(input.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure(message: "This HD is in use. Shut down its guest and close the machine before converting; Pause is not enough.")
        }
        guard let volume = try DiskFirstAid.volume(in: input), volume.superblock == 163840 + 8192,
              volume.state == 1 else {
            throw Failure(message: "Conversion requires a clean, single-partition NeXT disk with its filesystem at byte 163840. Shut down the guest cleanly first.")
        }
        // mkdir, unlike createDirectory, rejects any pre-existing destination.
        guard mkdir(folder.path, 0o700) == 0 else {
            throw Failure(message: "Choose a new destination folder. Existing files and folders are never replaced.")
        }
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: folder) } }
        let scratch = folder.appendingPathComponent(".conversion")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let output = scratch.appendingPathComponent("output")
        let errors = scratch.appendingPathComponent("errors")
        let kernelFile = scratch.appendingPathComponent("sdmach")
        let pair = Pair(ssd: folder.appendingPathComponent("ssd.img"), bootstrap: folder.appendingPathComponent("bootstrap.img"))
        func run(_ arguments: [String]) throws {
            try runHelper(helper, arguments: arguments, output: output, errors: errors)
        }
        for target in [pair.ssd, pair.bootstrap] {
            if clonefile(source.path, target.path, 0) != 0 { try FileManager.default.copyItem(at: source, to: target) }
        }
        var after = stat()
        guard stat(source.path, &after) == 0, before.st_ino == after.st_ino, before.st_dev == after.st_dev,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
            throw Failure(message: "The source changed during conversion. No converted images were kept.")
        }
        // Inspect a private copy: the original remains exclusively locked throughout.
        try run(["browse", "--raw", pair.bootstrap.path, "/sdmach"])
        let kernel = try Data(contentsOf: output)
        try patchedKernel(kernel).write(to: kernelFile)
        try run(["browse", "--raw", pair.bootstrap.path, "/private/etc/fstab"])
        let fstab = try String(contentsOf: output, encoding: .utf8)
        let entries = fstab.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .map { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) }.filter { !$0.isEmpty }
        guard entries.count == 1, entries[0].count >= 4,
              entries[0][0] == "/dev/sd0a", entries[0][1] == "/", entries[0][2] == "4.3" else {
            throw Failure(message: "Conversion currently supports one root filesystem on /dev/sd0a, without additional fstab mounts.")
        }
        // Keep the SSD's own boot kernel in sync so both copies contain the same driver.
        for target in [pair.bootstrap, pair.ssd] {
            try run(["mkfile", "--unlink", target.path, "/sdmach"])
            try run(["mkfile", "--from-file", target.path, "/sdmach", kernelFile.path])
            try run(["mkfile", "--chmod", target.path, "/sdmach", "0444"])
            try run(["fsck", "-p", target.path])
            try run(["fsck", "-n", target.path])
            try run(["browse", "--raw", target.path, "/sdmach"])
            guard try Data(contentsOf: output) == Data(contentsOf: kernelFile) else {
                throw Failure(message: "The converted kernel did not verify.")
            }
            let disk = try FileHandle(forUpdating: target)
            defer { try? disk.close() }
            try disk.synchronize()
        }
        try """
        MacXT SSD startup

        SSD: ssd.img
        Bootstrap: bootstrap.img
        Original HD (unchanged): \(source.path)

        Select both files in MacXT's SSD menu, then choose Startup: SSD and Start.
        The ROM loads the patched kernel from the bootstrap. That kernel sends root
        filesystem reads and writes to the separate PV SSD instead of SCSI.
        The guest still calls its root /dev/sd0a; the driver redirects its I/O.
        Keep this pair together. Subsequent guest changes are made to ssd.img.
        Use Startup: HD with the original HD to return to the original system.
        Shut down inside the guest before quitting or switching disks.
        Do not attach additional SCSI hard disks with this experimental root driver.
        Conversion verifies image contents, not a completed guest boot.
        """.write(to: folder.appendingPathComponent("ReadMe.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: scratch)
        complete = true
        return pair
    }

    private static func runHelper(_ helper: URL, arguments: [String], output: URL, errors: URL) throws {
        try Data().write(to: output)
        try Data().write(to: errors)
        let stdout = try FileHandle(forWritingTo: output)
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stdout.close(); try? stderr.close() }
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            let grace = Date().addingTimeInterval(2)
            while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw Failure(message: "SSD conversion timed out. The original HD is unchanged.")
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let message = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            throw Failure(message: "SSD conversion failed: \(arguments.first ?? "helper") (\(process.terminationStatus)). \(message.prefix(2000))")
        }
    }

    @MainActor private static var converting = false

    @MainActor static func present(for session: EmulatorSession) {
        guard !converting else { return }
        let introduction = NSAlert()
        introduction.messageText = "Convert HD to SSD"
        introduction.informativeText = "Creates a new PV SSD and matching patched bootstrap. Your original HD stays unchanged. Shut down the source guest and close its machine first. Only verified kernel versions and clean, single-partition disks are accepted."
        introduction.addButton(withTitle: "Choose HD…")
        introduction.addButton(withTitle: "Cancel")
        guard introduction.runModal() == .alertFirstButtonReturn,
              let source = session.choose("Choose the shut-down HD image to convert", in: "Documents") else { return }
        let save = NSSavePanel()
        save.title = "Create a new folder for the SSD and bootstrap"
        save.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-SSD"
        save.message = "A new folder will contain ssd.img and bootstrap.img. Existing folders will not be replaced."
        guard save.runModal() == .OK, let folder = save.url else { return }
        converting = true
        let progress = NSAlert()
        progress.messageText = "Converting HD to SSD…"
        progress.informativeText = "Creating and checking the SSD and bootstrap copies. The original HD is unchanged."
        let indicator = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 280, height: 20))
        indicator.style = .bar
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        progress.accessoryView = indicator
        progress.addButton(withTitle: "Please Wait").isEnabled = false
        let parent = NSApp.keyWindow
        if let parent { progress.beginSheetModal(for: parent) } else { progress.window.makeKeyAndOrderFront(nil) }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try convert(source: source, folder: folder) }
            }.value
            if let parent { parent.endSheet(progress.window) }
            progress.window.orderOut(nil)
            converting = false
            switch result {
            case .failure(let error): NSAlert(error: error).runModal()
            case .success(let pair):
                let alert = NSAlert()
                alert.messageText = "SSD and bootstrap created"
                alert.informativeText = "\(folder.path)\n\nSelect this pair and Startup: SSD for the next Start? The running guest is not restarted, and the HD selection stays unchanged."
                alert.addButton(withTitle: "Use for Next Start")
                alert.addButton(withTitle: "Not Now")
                if alert.runModal() == .alertFirstButtonReturn {
                    session.ssdURL = pair.ssd
                    session.ssdBootstrapURL = pair.bootstrap
                    session.ssdReadOnly = false
                    session.startupSSD = true
                }
            }
        }
    }
}
