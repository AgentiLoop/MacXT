// Exclusive image creation and OPENSTEP repair from CLEANROOM_II.md.
// (sections 4.7–4.9).
// Manual: none; Mac-side files. What is changed on the OPENSTEP 4.2 User CD is [compat].
import Foundation
import Darwin

public enum DiskImageTools {
    public enum ImageError: Error, LocalizedError {
        case unsupported, invalidSize
        public var errorDescription: String? {
            switch self {
            case .invalidSize: return "Choose a hard disk size from 16 through 2048 MiB."
            case .unsupported: return "Unsupported CD image. This tool requires the verified OPENSTEP 4.2 User CD layout, its backup disk label, and its m68k boot loader. No repair was made."
            }
        }
    }

    public static func createBlankHardDisk(at url: URL, mebibytes: Int) throws {
        guard (16...2048).contains(mebibytes) else { throw ImageError.invalidSize }
        try create(at: url) { output in
            try output.truncate(atOffset: UInt64(mebibytes) * 1_048_576)
        }
    }

    public static func validateOpenStepCD(at url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        _ = try label(from: input)
    }

    public static func createBootableOpenStepCopy(from source: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var repaired = try label(from: input)
        repaired.replaceSubrange(4..<8, with: [UInt8](repeating: 0, count: 4))
        repaired.replaceSubrange(0x7C..<0x84, with: [0, 0, 0, 0x30, 255, 255, 255, 255])
        repaired.replaceSubrange(0x84..<0x94, with: Array("sdmach".utf8) + [UInt8](repeating: 0, count: 10))
        let sum = checksum(repaired)
        repaired[0x22E] = UInt8(sum >> 8)
        repaired[0x22F] = UInt8(sum & 255)
        try input.seek(toOffset: 0)
        try create(at: destination) { output in
            while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
                try output.write(contentsOf: bytes)
            }
            try output.seek(toOffset: 0)
            try output.write(contentsOf: repaired)
        }
    }

    private static func label(from input: FileHandle) throws -> Data {
        do {
            guard try input.seekToEnd() == 512_180_224 else { throw ImageError.unsupported }
            try input.seek(toOffset: 8192)
            guard var label = try input.read(upToCount: 7680), label.count == 7680 else { throw ImageError.unsupported }
            func matches(_ offset: Int, _ bytes: [UInt8]) -> Bool {
                label[offset..<offset + bytes.count].elementsEqual(bytes)
            }
            guard matches(0, Array("dlV3".utf8)), matches(4, [0, 0, 0, 4]),
                  matches(12, Array("OPENSTEP_4.2".utf8) + [UInt8](repeating: 0, count: 12)),
                  matches(0x5C, [0, 0, 8, 0]), matches(0x7C, [0, 0, 0, 0x10]),
                  matches(0x80, [0, 0, 0, 0x30]),
                  matches(0x84, Array("mach_kernel".utf8) + [UInt8](repeating: 0, count: 5)) else { throw ImageError.unsupported }
            label.replaceSubrange(4..<8, with: [UInt8](repeating: 0, count: 4))
            guard checksum(label) == UInt32(label[0x22E]) << 8 | UInt32(label[0x22F]) else { throw ImageError.unsupported }
            try input.seek(toOffset: 0x18000)
            let loader: [UInt8] = [0xFE, 0xED, 0xFA, 0xCE, 0, 0, 0, 6, 0, 0, 0, 1, 0, 0, 0, 5, 0, 0, 0, 4, 0, 0, 2, 0x78, 0, 0, 0, 1]
            guard let header = try input.read(upToCount: loader.count), header.elementsEqual(loader) else { throw ImageError.unsupported }
            return label
        } catch { throw ImageError.unsupported }
    }

    private static func checksum(_ bytes: Data) -> UInt32 {
        var sum: UInt32 = 0
        for index in stride(from: 0, to: 0x22E, by: 2) {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
        }
        return ((sum & 0xFFFF) + (sum >> 16)) & 0xFFFF
    }

    private static func create(at url: URL, fill: (FileHandle) throws -> Void) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try fill(output)
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            Darwin.unlink(url.path)
            throw error
        }
    }
}
