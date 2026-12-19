// Fixed-length media and positioned transfers from CLEANROOM_II.md.
// (sections 4.1–4.6).
// Manual: none; Mac-side files, no hardware modelled.
import Foundation
import Darwin
import os

public final class Media: @unchecked Sendable {
    public enum MediaError: Error, CustomStringConvertible {
        case cannotOpen(String, String)
        case empty(String)
        public var description: String {
            switch self {
            case let .cannotOpen(path, reason): return "Could not open \(path): \(reason)"
            case let .empty(path): return "\(path) is empty"
            }
        }
    }
    public enum Backend: String, Sendable { case standard, solidState }
    public let url: URL?
    public let byteCount: Int
    public let isWritable: Bool
    public let backend: Backend
    private let descriptor: Int32
    private let memory: Data?
    private let deviceBlock: Int
    /// A medium laid out from pieces of another (see `AppleCDLayout`): each piece's first byte.
    private let underlying: Media?
    private let pieces: [(start: Int, piece: Piece)]
    private let lock = NSLock()
    private var pages: [Int: Data] = [:]
    private var arrival: [Int] = []
    private static let pageSize = 65_536
    private let transfers = OSAllocatedUnfairLock(initialState: 0)
    /// How many reads and writes have reached this medium; a drive light watches it change.
    public var activity: Int { underlying?.activity ?? transfers.withLock { $0 } }

    /// One run of a laid-out medium: bytes of its own, or a range of the medium it is laid out from.
    enum Piece {
        case bytes(Data)
        case source(Range<Int>)
        var count: Int {
            switch self {
            case let .bytes(data): return data.count
            case let .source(range): return range.count
            }
        }
    }

    /// A read-only medium made of `layout`, in order, taken from `base`.
    init(layout: [Piece], over base: Media) {
        var pieces: [(start: Int, piece: Piece)] = []
        var total = 0
        for piece in layout { pieces.append((total, piece)); total += piece.count }
        self.pieces = pieces
        underlying = base
        url = base.url
        byteCount = total
        isWritable = false
        backend = .standard
        descriptor = -1
        memory = nil
        deviceBlock = 0
    }

    public init(data: Data) {
        underlying = nil
        pieces = []
        url = nil
        byteCount = data.count
        isWritable = false
        backend = .standard
        descriptor = -1
        memory = Data(data)
        deviceBlock = 0
    }

    public init(url: URL, writable: Bool = false, backend: Backend = .standard) throws {
        let path = url.path
        var fd: Int32 = writable ? Darwin.open(path, O_RDWR) : -1
        let openedWritable = fd >= 0
        if fd < 0 { fd = Darwin.open(path, O_RDONLY) }
        guard fd >= 0 else { throw MediaError.cannotOpen(path, String(cString: strerror(errno))) }
        var keep = false
        defer { if !keep { Darwin.close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw MediaError.cannotOpen(path, String(cString: strerror(errno)))
        }
        let kind = info.st_mode & S_IFMT
        let regular = kind == S_IFREG
        let device = kind == S_IFCHR || kind == S_IFBLK
        if openedWritable && regular {
            var current = stat()
            guard flock(fd, LOCK_EX | LOCK_NB) == 0,
                  stat(path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else {
                throw MediaError.cannotOpen(path, "Disk is in use or changed while opening; try again after first aid finishes")
            }
        }
        var block: UInt32 = 0
        var length = 0
        if device {
            var blocks: UInt64 = 0
            if ioctl(fd, 0x40046418, &block) == 0 && ioctl(fd, 0x40086419, &blocks) == 0 {
                let unit = block == 2352 ? 2048 : UInt64(block)
                let product = blocks.multipliedReportingOverflow(by: unit)
                if !product.overflow, product.partialValue <= UInt64(Int.max) { length = Int(product.partialValue) }
            }
        } else {
            let end = lseek(fd, 0, SEEK_END)
            if end > 0 { length = Int(end) }
        }
        guard length > 0 else { throw MediaError.empty(path) }
        if backend == .solidState {
            guard regular, flock(fd, (openedWritable ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
                throw MediaError.cannotOpen(path, "SSD mode requires an unlocked regular disk image")
            }
        }
        self.url = url
        underlying = nil
        pieces = []
        byteCount = length
        isWritable = openedWritable && !device
        self.backend = backend
        descriptor = fd
        memory = nil
        deviceBlock = device ? Int(block) : 0
        keep = true
    }

    deinit {
        if descriptor >= 0 {
            if isWritable { fsync(descriptor) }
            Darwin.close(descriptor)
        }
    }

    public func read(_ range: Range<Int>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound <= byteCount else { return nil }
        if range.isEmpty { return Data() }
        if let underlying { return compose(range, from: underlying) }
        transfers.withLock { $0 &+= 1 }
        if let memory { return memory.subdata(in: range) }
        if backend == .solidState {
            lock.lock(); defer { lock.unlock() }
            var result = Data(count: range.count)
            var position = range.lowerBound
            while position < range.upperBound {
                let number = position / Self.pageSize
                let base = number * Self.pageSize
                if pages[number] == nil {
                    guard let loaded = fetch(at: base, count: min(Self.pageSize, byteCount - base)) else { return nil }
                    if arrival.count == 64 { pages.removeValue(forKey: arrival.removeFirst()) }
                    arrival.append(number)
                    pages[number] = loaded
                }
                let amount = min(range.upperBound - position, Self.pageSize - (position - base))
                let destination = position - range.lowerBound
                result.replaceSubrange(destination..<destination + amount,
                                       with: pages[number]![position - base..<position - base + amount])
                position += amount
            }
            return result
        }
        if deviceBlock == RawSector.size {
            let first = range.lowerBound / RawSector.payload
            let last = (range.upperBound - 1) / RawSector.payload + 1
            guard let raw = fetch(at: first * RawSector.size, count: (last - first) * RawSector.size) else { return nil }
            return RawSector.userData(in: raw, skip: range.lowerBound - first * RawSector.payload, count: range.count)
        }
        if deviceBlock > 0 {
            let start = range.lowerBound / deviceBlock * deviceBlock
            let end = ((range.upperBound - 1) / deviceBlock + 1) * deviceBlock
            guard let raw = fetch(at: start, count: end - start) else { return nil }
            return raw.subdata(in: range.lowerBound - start..<range.upperBound - start)
        }
        return fetch(at: range.lowerBound, count: range.count)
    }

    private func compose(_ range: Range<Int>, from base: Media) -> Data? {
        var result = Data()
        result.reserveCapacity(range.count)
        for (start, piece) in pieces where start < range.upperBound && start + piece.count > range.lowerBound {
            let lower = max(range.lowerBound, start) - start
            let upper = min(range.upperBound, start + piece.count) - start
            switch piece {
            case let .bytes(data): result.append(data.subdata(in: data.startIndex + lower..<data.startIndex + upper))
            case let .source(source):
                guard let part = base.read(source.lowerBound + lower..<source.lowerBound + upper) else { return nil }
                result.append(part)
            }
        }
        return result
    }

    private func fetch(at offset: Int, count: Int) -> Data? {
        var result = Data(count: count)
        let complete = result.withUnsafeMutableBytes { buffer in
            Transfer.complete(count) { done in
                pread(descriptor, buffer.baseAddress!.advanced(by: done), count - done, off_t(offset + done))
            }
        }
        return complete ? result : nil
    }

    public func write(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard isWritable, offset >= 0, offset <= byteCount, bytes.count <= byteCount - offset else { return false }
        if bytes.isEmpty { return true }
        transfers.withLock { $0 &+= 1 }
        if backend == .solidState { lock.lock() }
        defer { if backend == .solidState { lock.unlock() } }
        let complete = bytes.withUnsafeBytes { buffer in
            Transfer.complete(bytes.count) { done in
                pwrite(descriptor, buffer.baseAddress!.advanced(by: done), bytes.count - done, off_t(offset + done))
            }
        }
        if backend == .solidState {
            let end = offset + bytes.count
            let touched = arrival.filter { $0 >= offset / Self.pageSize && $0 <= (end - 1) / Self.pageSize }
            for number in touched {
                if complete {
                    let base = number * Self.pageSize
                    let lower = max(offset, base)
                    let upper = min(end, base + pages[number]!.count)
                    pages[number]!.replaceSubrange(lower - base..<upper - base, with: bytes[lower - offset..<upper - offset])
                } else { pages.removeValue(forKey: number) }
            }
            if !complete { arrival.removeAll { pages[$0] == nil } }
        }
        return complete
    }
}

enum Transfer {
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

enum RawSector {
    static let size = 2352
    static let payload = 2048
    static let header = 16
    static let sync: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0]
    static func userData(in raw: Data, skip: Int, count: Int) -> Data? {
        var output = Data(count: count)
        for sector in 0..<(raw.count / size) {
            let start = raw.startIndex + sector * size
            guard raw[start..<start + sync.count].elementsEqual(sync), raw[start + 15] == 1 else { return nil }
            let lower = max(skip, sector * payload)
            let upper = min(skip + count, (sector + 1) * payload)
            if lower < upper {
                let source = start + header + lower - sector * payload
                output.replaceSubrange(lower - skip..<upper - skip, with: raw[source..<source + upper - lower])
            }
        }
        return output
    }
}
