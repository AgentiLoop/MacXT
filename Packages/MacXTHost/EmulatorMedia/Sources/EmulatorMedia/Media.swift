// What is in a drive: a run of bytes that can be read, and written if it is a file opened for
// that. From CLEANROOM_II.md, sections 4.1 to 4.3. Where the bytes are is a `MediaStore`:
// FileStore.swift, DeviceStore.swift, LaidOutStore.swift, or memory.
// Manual: none; Mac-side files, no hardware modelled.
import Foundation
import Darwin
import os

/// Where a medium's bytes are. `Media` has checked every range before it gets here, and none
/// is empty.
protocol MediaStore: Sendable {
    /// Fills `target` with the bytes from `offset` on, all of it, or answers false.
    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool
}

extension MediaStore {
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool { false }
}

public final class Media: Sendable {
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

    public let url: URL?
    public let byteCount: Int
    public let isWritable: Bool
    private let store: any MediaStore
    private let transfers: OSAllocatedUnfairLock<Int>

    /// How many reads and writes have reached this medium; a drive light watches it change.
    public var activity: Int { transfers.withLock { $0 } }

    private init(url: URL?, byteCount: Int, isWritable: Bool, store: any MediaStore,
                 transfers: OSAllocatedUnfairLock<Int> = .init(initialState: 0)) {
        (self.url, self.byteCount, self.isWritable, self.store) = (url, byteCount, isWritable, store)
        self.transfers = transfers
    }

    public convenience init(data: Data) {
        self.init(url: nil, byteCount: data.count, isWritable: false, store: MemoryStore(bytes: Data(data)))
    }

    public convenience init(url: URL, writable: Bool = false) throws {
        let opened = try OpenedFile(path: url.path, writable: writable)
        let store: any MediaStore = opened.isDevice
            ? DeviceStore(opened.descriptor, blockSize: opened.blockSize, byteCount: opened.byteCount)
            : FileStore(opened.descriptor, byteCount: opened.byteCount)
        self.init(url: url, byteCount: opened.byteCount, isWritable: opened.isWritable && !opened.isDevice, store: store)
    }

    /// A read-only medium made of `pieces`, in order, some of them stretches of `base`. What is
    /// read of it counts as read of `base`.
    convenience init(pieces: [LaidOutStore.Piece], over base: Media) {
        let store = LaidOutStore(pieces, over: base.store, of: base.byteCount)
        self.init(url: base.url, byteCount: store.byteCount, isWritable: false, store: store, transfers: base.transfers)
    }

    public func read(_ range: Range<Int>) -> Data? {
        guard range.lowerBound >= 0, range.upperBound <= byteCount else { return nil }
        guard !range.isEmpty else { return Data() }
        transfers.withLock { $0 &+= 1 }
        let target = UnsafeMutableRawBufferPointer.allocate(byteCount: range.count, alignment: 16)
        guard store.read(into: target, at: range.lowerBound) else {
            target.deallocate()
            return nil
        }
        return Data(bytesNoCopy: target.baseAddress!, count: range.count, deallocator: .custom { memory, _ in memory.deallocate() })
    }

    public func write(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard isWritable, offset >= 0, offset <= byteCount, bytes.count <= byteCount - offset else { return false }
        guard !bytes.isEmpty else { return true }
        transfers.withLock { $0 &+= 1 }
        return bytes.withUnsafeBytes { store.write($0, at: offset) }
    }
}

/// Bytes the program holds.
struct MemoryStore: MediaStore {
    /// Its first index is 0.
    let bytes: Data

    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        bytes.copyBytes(to: target, from: offset..<offset + target.count) == target.count
    }
}
