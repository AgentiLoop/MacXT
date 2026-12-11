import Foundation
import Darwin

/// Image creation helpers: blank hard disks and a bootable copy of the OPENSTEP 4.2 User CD.
public enum DiskImageTools {
    public enum ImageError: Error, LocalizedError {
        case unsupported, invalidSize

        public var errorDescription: String? {
            switch self {
            case .unsupported:
                "Unsupported CD image. This tool requires the verified OPENSTEP 4.2 User CD layout, its backup disk label, and its m68k boot loader. No repair was made."
            case .invalidSize:
                "Choose a hard disk size from 16 through 2048 MiB."
            }
        }
    }

    public static func createBlankHardDisk(at url: URL, mebibytes: Int) throws {
        guard (16...2048).contains(mebibytes) else { throw ImageError.invalidSize }
        try FreshFile.create(at: url) { out in
            try out.truncate(atOffset: UInt64(mebibytes) << 20)
        }
    }

    public static func createBootableOpenStepCopy(from source: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let label = try OpenStepCD.repairedLabel(from: input)
        try input.seek(toOffset: 0)
        try FreshFile.create(at: destination) { out in
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
            }
            try out.seek(toOffset: 0)
            try out.write(contentsOf: label)
        }
    }

    public static func validateOpenStepCD(at url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        _ = try OpenStepCD.repairedLabel(from: input)
    }
}

// MARK: - OPENSTEP 4.2 User CD

/// Knowledge about the one CD image this tool supports.
private enum OpenStepCD {
    static let imageLength: UInt64 = 512_180_224
    static let labelOffset: UInt64 = 8_192
    static let labelLength = 7_680
    static let loaderOffset: UInt64 = 0x18000
    static let loaderHeader: [UInt8] = [
        0xFE, 0xED, 0xFA, 0xCE, 0, 0, 0, 6, 0, 0, 0, 1, 0, 0, 0, 5,
        0, 0, 0, 4, 0, 0, 2, 0x78, 0, 0, 0, 1,
    ]

    /// Each rule names a byte run in the label and the bytes it must hold.
    static let expectations: [(at: Int, bytes: [UInt8])] = [
        (0, Array("dlV3".utf8)),
        (4, word(4)),
        (12, padded("OPENSTEP_4.2", to: 24)),
        (0x5C, word(2048)),
        (0x7C, word(0x10)),
        (0x80, word(0x30)),
        (0x84, padded("mach_kernel", to: 16)),
    ]

    static func repairedLabel(from file: FileHandle) throws -> Data {
        guard try file.seekToEnd() == imageLength else { throw DiskImageTools.ImageError.unsupported }

        try file.seek(toOffset: labelOffset)
        guard let raw = try file.read(upToCount: labelLength), raw.count == labelLength else {
            throw DiskImageTools.ImageError.unsupported
        }
        var label = DiskLabel(bytes: [UInt8](raw))
        guard expectations.allSatisfy({ label.holds($0.bytes, at: $0.at) }) else {
            throw DiskImageTools.ImageError.unsupported
        }
        label.splice(word(0), at: 4)
        guard label.storedChecksum == label.computedChecksum else { throw DiskImageTools.ImageError.unsupported }

        try file.seek(toOffset: loaderOffset)
        guard try file.read(upToCount: loaderHeader.count).map(Array.init) == loaderHeader else {
            throw DiskImageTools.ImageError.unsupported
        }

        label.splice(word(0x30) + [0xFF, 0xFF, 0xFF, 0xFF], at: 0x7C)
        label.splice(padded("sdmach", to: 16), at: 0x84)
        label.storedChecksum = label.computedChecksum
        return Data(label.bytes)
    }

    static func word(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
    }

    static func padded(_ text: String, to width: Int) -> [UInt8] {
        let ascii = Array(text.utf8)
        return ascii + [UInt8](repeating: 0, count: width - ascii.count)
    }
}

/// A NeXT disk label held as raw bytes, with its folded 16-bit checksum at $22E.
private struct DiskLabel {
    static let checksumOffset = 0x22E

    var bytes: [UInt8]

    func holds(_ expected: [UInt8], at offset: Int) -> Bool {
        bytes[offset ..< offset + expected.count].elementsEqual(expected)
    }

    mutating func splice(_ run: [UInt8], at offset: Int) {
        bytes.replaceSubrange(offset ..< offset + run.count, with: run)
    }

    var computedChecksum: UInt16 {
        let total = stride(from: 0, to: Self.checksumOffset, by: 2).reduce(UInt32(0)) { sum, i in
            sum &+ (UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1]))
        }
        return UInt16(truncatingIfNeeded: total &+ (total >> 16))
    }

    var storedChecksum: UInt16 {
        get { UInt16(bytes[Self.checksumOffset]) << 8 | UInt16(bytes[Self.checksumOffset + 1]) }
        set { splice([UInt8(newValue >> 8), UInt8(newValue & 0xFF)], at: Self.checksumOffset) }
    }
}

// MARK: - Never-replacing creation

private enum FreshFile {
    /// Creates `url` only if nothing (not even a dangling or live symlink) is there, fills it,
    /// syncs it, and removes it again if anything goes wrong.
    static func create(at url: URL, fill: (FileHandle) throws -> Void) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            try fill(handle)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            unlink(url.path)
            throw error
        }
    }
}
