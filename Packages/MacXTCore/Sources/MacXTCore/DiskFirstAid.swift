import Foundation
import Darwin

/// Offline first aid. The checker only writes a disposable copy; the original is
/// replaced atomically after verification, with a separate pre-repair backup kept.
enum DiskFirstAid {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Volume: Equatable {
        let superblock: UInt64
        let state: UInt8
    }

    static var helper: URL? {
        let executable = Bundle.main.executableURL?.deletingLastPathComponent()
        let bundled = executable?.appendingPathComponent("nextufs")
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        guard let executable else { return nil }
        return sequence(first: executable) { $0.deletingLastPathComponent() }.prefix(6)
            .map { $0.appendingPathComponent("first-aid/nextufs") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The classic big-endian dlV3 layout used by the supported m68k disks.
    /// Do not scan for magic numbers and guess which partition should be repaired.
    static func volume(in file: FileHandle) throws -> Volume? {
        try file.seek(toOffset: 0)
        let header = try file.read(upToCount: 8192) ?? Data()
        guard header.count >= 560 else { throw Failure(message: "Disk image is too short to inspect.") }
        if header.allSatisfy({ $0 == 0 }) { return nil } // Unformatted installer disk.
        func number(_ at: Int, _ count: Int) -> UInt64 {
            header[at..<at + count].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        guard header.prefix(4) == Data("dlV3".utf8), number(4, 4) == 0,
              header[188] == Character("a").asciiValue else {
            throw Failure(message: "First aid supports single-partition, big-endian NeXT dlV3 disk images only.")
        }
        let total = stride(from: 0, to: 558, by: 2).reduce(UInt64(0)) { $0 + number($1, 2) }
        guard (total + (total >> 16)) & 0xffff == number(558, 2) else {
            throw Failure(message: "The NeXT disk label checksum is invalid; no repair was attempted.")
        }
        for partition in 1..<8 {
            let base = number(190 + partition * 46, 4)
            let size = number(194 + partition * 46, 4)
            guard size == 0 || base == 0xffff_ffff || size == 0xffff_ffff else {
                throw Failure(message: "Automatic first aid does not support disks with multiple partitions.")
            }
        }
        let sector = number(92, 4)
        guard [512, 1024, 2048].contains(sector) else {
            throw Failure(message: "Unsupported NeXT disk sector size.")
        }
        let base = (number(112, 2) + number(190, 4)) * sector
        let length = number(194, 4) * sector
        let end = try file.seekToEnd()
        guard length >= 16384, base <= end, length <= end - base else {
            throw Failure(message: "The NeXT partition extends beyond its disk image.")
        }
        try file.seek(toOffset: base + 8192)
        let block = try file.read(upToCount: 8192) ?? Data()
        guard block.count == 8192, Array(block[1372..<1376]) == [0, 1, 0x19, 0x54] else {
            throw Failure(message: "The NeXT UFS superblock is invalid; no repair was attempted.")
        }
        return Volume(superblock: base + 8192, state: block[209])
    }

    @discardableResult
    static func prepare(_ image: URL, checker: URL? = helper) throws -> URL? {
        let image = image.resolvingSymlinksInPath()
        let original = try FileHandle(forUpdating: image)
        defer { try? original.close() }
        var before = stat()
        guard fstat(original.fileDescriptor, &before) == 0,
              before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1 else {
            throw Failure(message: "First aid requires a regular disk image without hard links.")
        }
        guard flock(original.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure(message: "The hard disk is in use by another machine. Stop it before starting.")
        }
        guard let volume = try volume(in: original), volume.state != 1 else { return nil }
        guard let checker else {
            throw Failure(message: "The disk needs first aid, but the nextufs helper is missing. Build it with Bundle/build-first-aid.sh or use a complete MacXT.app.")
        }
        let folder = image.deletingLastPathComponent()
        let identifier = UUID().uuidString
        let work = folder.appendingPathComponent(".MacXT-first-aid-\(identifier).img")
        let backup = folder.appendingPathComponent(image.lastPathComponent + ".before-first-aid-\(identifier).bak")
        let log = folder.appendingPathComponent(image.lastPathComponent + ".first-aid-\(identifier).log")
        defer { try? FileManager.default.removeItem(at: work) }
        try copy(image, to: work)
        try Data().write(to: log, options: .withoutOverwriting)
        do {
            try run(checker, arguments: ["fsck", "-p", work.path], log: log)
            try run(checker, arguments: ["fsck", "-n", work.path], log: log)
            let repaired = try FileHandle(forUpdating: work)
            defer { try? repaired.close() }
            guard try self.volume(in: repaired)?.state == 1 else {
                throw Failure(message: "The checker did not leave a clean filesystem.")
            }
            try repaired.synchronize()
            var current = stat()
            guard stat(image.path, &current) == 0,
                  current.st_ino == before.st_ino, current.st_dev == before.st_dev,
                  current.st_size == before.st_size,
                  current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
                throw Failure(message: "The original disk changed during first aid; the repaired copy was not installed.")
            }
            try copy(image, to: backup)
            let saved = try FileHandle(forUpdating: backup)
            try saved.synchronize()
            try saved.close()
            guard flock(repaired.fileDescriptor, LOCK_EX | LOCK_NB) == 0,
                  rename(work.path, image.path) == 0 else {
                throw Failure(message: "Could not install the repaired image. Backup: \(backup.path)")
            }
            let keep: Set = [backup.lastPathComponent, log.lastPathComponent]
            let prefixes = [".before-first-aid-", ".first-aid-"].map { image.lastPathComponent + $0 }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where !keep.contains(name) && prefixes.contains(where: name.hasPrefix) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            return backup
        } catch {
            throw Failure(message: "\(error.localizedDescription) Original disk retained. First-aid log: \(log.path)")
        }
    }

    private static func copy(_ source: URL, to target: URL) throws {
        if clonefile(source.path, target.path, 0) == 0 { return }
        try FileManager.default.copyItem(at: source, to: target)
    }

    private static func run(_ checker: URL, arguments: [String], log: URL) throws {
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        try output.write(contentsOf: Data((arguments.joined(separator: " ") + "\n").utf8))
        let process = Process()
        process.executableURL = checker
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            let grace = Date().addingTimeInterval(2)
            while process.isRunning, Date() < grace { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw Failure(message: "Disk first aid timed out.")
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Failure(message: "Disk first aid could not safely repair or verify this filesystem (status \(process.terminationStatus)).")
        }
    }
}
