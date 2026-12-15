import Foundation
import Darwin

/// A fixed-size block store: bytes in memory, an image file, or a host raw device.
public final class Media: @unchecked Sendable {
    public enum MediaError: Error, CustomStringConvertible {
        case cannotOpen(String, String)
        case empty(String)

        public var description: String {
            switch self {
            case let .cannotOpen(path, why): "Could not open \(path): \(why)"
            case let .empty(path): "\(path) is empty"
            }
        }
    }

    public enum Backend: String, Sendable {
        case standard, solidState
    }

    public let url: URL?
    public let byteCount: Int
    public let isWritable: Bool
    public let backend: Backend

    private let store: Store

    public init(data: Data) {
        url = nil
        byteCount = data.count
        isWritable = false
        backend = .standard
        store = .bytes(data)
    }

    public init(url: URL, writable: Bool = false, backend: Backend = .standard) throws {
        let path = url.path
        let handle = try Descriptor(path: path, wantWrite: writable)
        let geometry = handle.geometry()
        guard geometry.size > 0 else {
            handle.release()
            throw MediaError.empty(path)
        }
        if backend == .solidState {
            var info = stat()
            guard fstat(handle.fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  flock(handle.fd, handle.writable ? LOCK_EX | LOCK_NB : LOCK_SH | LOCK_NB) == 0 else {
                handle.release()
                throw MediaError.cannotOpen(path, "SSD mode requires an unlocked regular disk image")
            }
        }
        self.url = url
        byteCount = geometry.size
        isWritable = handle.writable && !geometry.isDevice
        self.backend = backend
        store = backend == .solidState
            ? .solidState(SolidStateStore(handle: handle, size: geometry.size))
            : .descriptor(handle, unit: geometry.unit)
    }

    deinit {
        if case let .descriptor(handle, _) = store { handle.release() }
    }

    public func read(_ range: Range<Int>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound <= byteCount else { return nil }
        switch store {
        case let .bytes(data):
            return Data(data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound])
        case _ where range.isEmpty:
            return Data()
        case let .solidState(store):
            return store.read(range)
        case let .descriptor(handle, unit) where unit == RawSector.size:
            return RawSector.userData(of: handle, covering: range)
        case let .descriptor(handle, unit):
            let window = range.widened(to: unit)
            guard let chunk = handle.pread(count: window.count, at: window.lowerBound) else { return nil }
            // An image file's read is already the range asked for: no second copy.
            if window == range { return chunk }
            return chunk.subdata(in: (range.lowerBound - window.lowerBound) ..< (range.upperBound - window.lowerBound))
        }
    }

    public func write(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard isWritable, offset >= 0, offset <= byteCount, bytes.count <= byteCount - offset else { return false }
        switch store {
        case let .descriptor(handle, _): return handle.pwrite(bytes, at: offset)
        case let .solidState(store): return store.write(bytes, at: offset)
        case .bytes: return false
        }
    }
}

// MARK: - Backing

private enum Store {
    case bytes(Data)
    case descriptor(Descriptor, unit: Int)
    case solidState(SolidStateStore)
}

/// Bounded read cache with positioned write-through: no dirty data waits for eviction.
private final class SolidStateStore {
    private let handle: Descriptor
    private let size: Int
    private let lock = NSLock()
    private let pageSize = 64 * 1024
    private let capacity = 64
    private var pages: [Int: Data] = [:]
    private var order: [Int] = []

    init(handle: Descriptor, size: Int) {
        self.handle = handle
        self.size = size
    }

    deinit { handle.release() }

    func read(_ range: Range<Int>) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        var result = Data()
        var offset = range.lowerBound
        while offset < range.upperBound {
            let page = offset / pageSize
            let start = page * pageSize
            let data: Data
            if let cached = pages[page] {
                data = cached
            } else {
                guard let loaded = handle.pread(count: min(pageSize, size - start), at: start) else { return nil }
                if order.count == capacity { pages.removeValue(forKey: order.removeFirst()) }
                pages[page] = loaded
                order.append(page)
                data = loaded
            }
            let count = min(range.upperBound - offset, data.count - (offset - start))
            if count == range.count {
                return Data(data[(offset - start)..<(offset - start + count)])
            }
            if offset == range.lowerBound { result.reserveCapacity(range.count) }
            result.append(data[(offset - start)..<(offset - start + count)])
            offset += count
        }
        return result
    }

    func write(_ bytes: [UInt8], at offset: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !bytes.isEmpty else { return true }
        let affected = offset / pageSize ... (offset + bytes.count - 1) / pageSize
        guard handle.pwrite(bytes, at: offset) else {
            // A failed transfer may have changed a prefix of any affected page.
            for page in affected { pages.removeValue(forKey: page) }
            order.removeAll { affected.contains($0) }
            return false
        }
        // Keep resident pages coherent without rereading them or changing FIFO order.
        // Missing pages remain absent; the cache never grows on a write.
        for page in affected where pages[page] != nil {
            let start = page * pageSize
            let lower = max(offset, start)
            let upper = min(offset + bytes.count, start + pageSize)
            if lower == start && upper == min(start + pageSize, size) {
                pages[page] = Data(bytes[(lower - offset)..<(upper - offset)])
            } else {
                pages[page]?.replaceSubrange((lower - start)..<(upper - start),
                                             with: bytes[(lower - offset)..<(upper - offset)])
            }
        }
        return true
    }
}

private struct Geometry {
    var size: Int
    var unit: Int
    var isDevice: Bool
}

/// Thin owner of a POSIX file descriptor.
private final class Descriptor {
    private(set) var fd: Int32
    let writable: Bool

    init(path: String, wantWrite: Bool) throws {
        let rw = wantWrite ? open(path, O_RDWR) : -1
        if rw >= 0 {
            var opened = stat()
            if fstat(rw, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG {
                var current = stat()
                guard flock(rw, LOCK_EX | LOCK_NB) == 0,
                      stat(path, &current) == 0,
                      current.st_dev == opened.st_dev, current.st_ino == opened.st_ino else {
                    close(rw)
                    throw Media.MediaError.cannotOpen(path, "Disk is in use or changed while opening; try again after first aid finishes")
                }
            }
            fd = rw
            writable = true
            return
        }
        let ro = open(path, O_RDONLY)
        guard ro >= 0 else {
            throw Media.MediaError.cannotOpen(path, String(cString: strerror(errno)))
        }
        fd = ro
        writable = false
    }

    func release() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    func geometry() -> Geometry {
        var info = stat()
        let kind = fstat(fd, &info) == 0 ? info.st_mode & S_IFMT : 0
        guard kind == S_IFCHR || kind == S_IFBLK else {
            return Geometry(size: Int(lseek(fd, 0, SEEK_END)), unit: 1, isDevice: false)
        }
        var blockSize: UInt32 = 0
        var blockCount: UInt64 = 0
        guard ioctl(fd, 0x4004_6418, &blockSize) == 0, ioctl(fd, 0x4008_6419, &blockCount) == 0 else {
            return Geometry(size: 0, unit: 1, isDevice: true)
        }
        let unit = Int(blockSize)
        let visible = unit == RawSector.size ? RawSector.payload : unit
        return Geometry(size: Int(blockCount) * visible, unit: unit, isDevice: true)
    }

    func pread(count: Int, at offset: Int) -> Data? {
        var buffer = Data(count: count)
        let whole = buffer.withUnsafeMutableBytes { bytes in
            Transfer.complete(count) { done in
                Darwin.pread(fd, bytes.baseAddress.map { $0 + done }, count - done, off_t(offset + done))
            }
        }
        return whole ? buffer : nil
    }

    func pwrite(_ bytes: [UInt8], at offset: Int) -> Bool {
        bytes.withUnsafeBytes { source in
            Transfer.complete(bytes.count) { done in
                Darwin.pwrite(fd, source.baseAddress.map { $0 + done }, bytes.count - done, off_t(offset + done))
            }
        }
    }
}

/// A positioned transfer carried through to its last byte.
enum Transfer {
    /// Calls `step` with the number of bytes done so far until `count` are done; `step`
    /// returns what the system call returned. A call the system interrupted is made again
    /// and a short one is continued from where it stopped. An error, or a call that moves
    /// nothing, fails the transfer.
    static func complete(_ count: Int, _ step: (_ done: Int) -> Int) -> Bool {
        var done = 0
        while done < count {
            let moved = step(done)
            if moved < 0 && errno == EINTR { continue }
            guard moved > 0 else { return false }
            done += moved
        }
        return true
    }
}

/// Mode 1 raw CD sectors: 12 sync bytes, 3 address bytes, a mode byte, then 2048 user bytes.
enum RawSector {
    static let size = 2352
    static let payload = 2048
    static let header = 16
    static let sync: [UInt8] = [0x00] + Array(repeating: 0xFF, count: 10) + [0x00]

    fileprivate static func userData(of handle: Descriptor, covering range: Range<Int>) -> Data? {
        let sectors = range.lowerBound / payload ..< (range.upperBound + payload - 1) / payload
        guard let raw = handle.pread(count: sectors.count * size, at: sectors.lowerBound * size) else { return nil }
        return userData(in: raw, skip: range.lowerBound - sectors.lowerBound * payload, count: range.count)
    }

    static func userData(in raw: Data, skip: Int, count: Int) -> Data? {
        var result = Data(count: count)
        let valid = raw.withUnsafeBytes { source in
            result.withUnsafeMutableBytes { destination in
                for start in stride(from: 0, to: source.count, by: size) {
                    guard sync.enumerated().allSatisfy({ source[start + $0.offset] == $0.element }),
                          source[start + 15] == 1 else { return false }
                    let position = start / size * payload
                    let lower = max(skip, position)
                    let upper = min(skip + count, position + payload)
                    if lower < upper {
                        destination.baseAddress!.advanced(by: lower - skip).copyMemory(
                            from: source.baseAddress!.advanced(by: start + header + lower - position),
                            byteCount: upper - lower)
                    }
                }
                return true
            }
        }
        return valid ? result : nil
    }
}

private extension Range where Bound == Int {
    func widened(to unit: Int) -> Range<Int> {
        (lowerBound / unit) * unit ..< ((upperBound + unit - 1) / unit) * unit
    }
}
