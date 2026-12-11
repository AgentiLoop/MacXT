// Legacy extraction from MacXT; see EXTRACTION.json.
import Foundation
import Darwin

/// Image creation never replaces a file, including a symlink to an existing image.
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
        try create(at: url) { output in
            try output.truncate(atOffset: UInt64(mebibytes) * 1024 * 1024)
        }
    }

    public static func createBootableOpenStepCopy(from source: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let label = try repairedLabel(in: input)
        try create(at: destination) { output in
            try input.seek(toOffset: 0)
            while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
                try output.write(contentsOf: data)
            }
            try output.seek(toOffset: 0)
            try output.write(contentsOf: label)
        }
    }

    public static func validateOpenStepCD(at url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        _ = try repairedLabel(in: input)
    }

    private static func repairedLabel(in input: FileHandle) throws -> Data {
        // Only the 512,180,224-byte User CD layout verified with the NeXT ROM is supported.
        guard try input.seekToEnd() == 512_180_224 else { throw ImageError.unsupported }
        try input.seek(toOffset: 8192)
        guard var label = try input.read(upToCount: 7680), label.count == 7680 else {
            throw ImageError.unsupported
        }
        func word(_ offset: Int) -> UInt32 {
            label[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        guard label.prefix(4) == Data("dlV3".utf8), word(4) == 4,
              label[12..<36] == Data("OPENSTEP_4.2".utf8) + Data(repeating: 0, count: 12),
              word(0x5c) == 2048, word(0x7c) == 0x10, word(0x80) == 0x30,
              label[0x84..<0x94] == Data("mach_kernel".utf8) + Data(repeating: 0, count: 5) else {
            throw ImageError.unsupported
        }
        // NeXT checksums omit the label's on-disk block number.
        label.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        func checksum(_ data: Data) -> UInt16 {
            let sum = stride(from: 0, to: 0x22e, by: 2).reduce(UInt32(0)) {
                $0 + (UInt32(data[$1]) << 8) + UInt32(data[$1 + 1])
            }
            return UInt16(truncatingIfNeeded: sum + (sum >> 16))
        }
        guard checksum(label) == UInt16(label[0x22e]) << 8 | UInt16(label[0x22f]) else {
            throw ImageError.unsupported
        }
        try input.seek(toOffset: 0x18000)
        let header: [UInt8] = [0xfe, 0xed, 0xfa, 0xce, 0, 0, 0, 6, 0, 0, 0, 1,
                              0, 0, 0, 5, 0, 0, 0, 4, 0, 0, 2, 0x78, 0, 0, 0, 1]
        guard try input.read(upToCount: header.count) == Data(header) else {
            throw ImageError.unsupported
        }
        label.replaceSubrange(0x7c..<0x84, with: [0, 0, 0, 0x30, 0xff, 0xff, 0xff, 0xff])
        label.replaceSubrange(0x84..<0x94, with: Data("sdmach".utf8) + Data(repeating: 0, count: 10))
        let sum = checksum(label)
        label[0x22e] = UInt8(sum >> 8)
        label[0x22f] = UInt8(truncatingIfNeeded: sum)
        return label
    }

    private static func create(at url: URL, write: (FileHandle) throws -> Void) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try write(output)
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
