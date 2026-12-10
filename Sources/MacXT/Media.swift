import Foundation
import IOKit

/// What a drive reads and writes: an image in memory, an image file, or a host device
/// such as the disc in a CD-ROM drive (`/dev/rdiskN`). Files and devices are read in
/// place; only image files are ever written.
final class Media: @unchecked Sendable {
    enum MediaError: Error, CustomStringConvertible {
        case cannotOpen(String, String), empty(String)

        var description: String {
            switch self {
            case .cannotOpen(let path, let reason): "Could not open \(path): \(reason)"
            case .empty(let path): "\(path) is empty"
            }
        }
    }

    let url: URL?
    let byteCount: Int
    let isWritable: Bool
    private let memory: Data
    private let descriptor: Int32
    // A device is read in whole blocks of this size; 1 for a file.
    private let deviceBlock: Int

    init(data: Data) {
        url = nil
        memory = data
        byteCount = data.count
        isWritable = false
        descriptor = -1
        deviceBlock = 1
    }

    /// Opens the file or device at `url`, for writing too when `writable` is set and the
    /// file allows it.
    init(url: URL, writable: Bool = false) throws {
        var descriptor: Int32 = -1
        var opened = false
        if writable {
            descriptor = open(url.path, O_RDWR)
            opened = descriptor >= 0
        }
        if descriptor < 0 { descriptor = open(url.path, O_RDONLY) }
        guard descriptor >= 0 else { throw MediaError.cannotOpen(url.path, String(cString: strerror(errno))) }
        var status = stat()
        fstat(descriptor, &status)
        var size = 0, block = 1
        if status.st_mode & S_IFMT == S_IFCHR || status.st_mode & S_IFMT == S_IFBLK {
            // DKIOCGETBLOCKSIZE and DKIOCGETBLOCKCOUNT of <sys/disk.h>.
            var blockSize: UInt32 = 0, blockCount: UInt64 = 0
            if ioctl(descriptor, 0x4004_6418, &blockSize) == 0, ioctl(descriptor, 0x4008_6419, &blockCount) == 0 {
                block = Int(blockSize)
                size = Int(blockCount) * (block == 2352 ? 2048 : block)
            }
            opened = false
        } else {
            size = Int(lseek(descriptor, 0, SEEK_END))
        }
        guard size > 0 else {
            close(descriptor)
            throw MediaError.empty(url.path)
        }
        self.url = url
        memory = Data()
        byteCount = size
        isWritable = opened
        self.descriptor = descriptor
        deviceBlock = block
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    /// The bytes of `range`, or nil when they cannot all be read.
    func read(_ range: Range<Int>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound <= byteCount else { return nil }
        guard descriptor >= 0 else { return memory.subdata(in: range) }
        if range.isEmpty { return Data() }
        if deviceBlock == 2352 {
            let first = range.lowerBound / 2048
            let last = (range.upperBound + 2047) / 2048
            var raw = Data(count: (last - first) * 2352)
            let count = raw.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, off_t(first * 2352)) }
            guard count == raw.count else { return nil }
            var data = Data(capacity: (last - first) * 2048)
            for sector in stride(from: 0, to: raw.count, by: 2352) {
                // Mode 1 sectors have a 16-byte header before their 2048 data bytes.
                guard raw[sector] == 0, raw[sector + 11] == 0, raw[sector + 15] == 1,
                      raw[(sector + 1)..<(sector + 11)].allSatisfy({ $0 == 0xFF }) else { return nil }
                data.append(raw[(sector + 16)..<(sector + 2064)])
            }
            return data.subdata(in: (range.lowerBound - first * 2048)..<(range.upperBound - first * 2048))
        }
        let start = range.lowerBound / deviceBlock * deviceBlock
        let end = (range.upperBound + deviceBlock - 1) / deviceBlock * deviceBlock
        var data = Data(count: end - start)
        let count = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, end - start, off_t(start)) }
        guard count == end - start else { return nil }
        return start == range.lowerBound && end == range.upperBound
            ? data : data.subdata(in: range.lowerBound - start..<range.upperBound - start)
    }

    /// Stores `bytes` at `offset` of a writable image file.
    func write(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard isWritable, offset >= 0, offset + bytes.count <= byteCount else { return false }
        return pwrite(descriptor, bytes, bytes.count, off_t(offset)) == bytes.count
    }
}

/// A disc in one of the host's CD, DVD or Blu-ray drives.
struct HostDisc: Identifiable, Hashable {
    /// The device's BSD name, such as "disk7".
    let bsdName: String
    /// What to call it: the volume's or the drive's name.
    let name: String
    let byteCount: Int
    var id: String { bsdName }
    /// The raw device, which reads the disc without the host's file system.
    var url: URL { URL(fileURLWithPath: "/dev/r" + bsdName) }

    /// The discs now in the host's optical drives. `mediaClasses` are the I/O Kit media
    /// classes to look for.
    static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc] {
        var discs: [HostDisc] = []
        for mediaClass in mediaClasses {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(mediaClass), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard property("Whole") as? Bool == true, let bsdName = property("BSD Name") as? String,
                      !discs.contains(where: { $0.bsdName == bsdName }) else { continue }
                // The drive's own name is with one of the media object's parents.
                let characteristics = IORegistryEntrySearchCFProperty(
                    service, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
                let drive = [characteristics?["Vendor Name"], characteristics?["Product Name"]]
                    .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    .joined(separator: " ")
                discs.append(HostDisc(bsdName: bsdName, name: drive.isEmpty ? bsdName : "\(drive) (\(bsdName))",
                                      byteCount: (property("Size") as? NSNumber)?.intValue ?? 0))
            }
        }
        return discs.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }
}
