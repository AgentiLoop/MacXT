// Opening a file or a device, and a medium in a file. From CLEANROOM_II.md, sections 4.1, 4.3,
// 4.4 and 4.5.
// Manual: none; macOS's open(2), flock(2), pread(2) and fcntl(2) (F_RDADVISE).
import Foundation
import Darwin
import os

/// A descriptor, closed when nothing uses it any more, and any lock on the file with it.
final class Descriptor: Sendable {
    let number: Int32
    private let synchronizes: Bool

    init(_ number: Int32, synchronizes: Bool = false) { (self.number, self.synchronizes) = (number, synchronizes) }

    deinit {
        if synchronizes { fsync(number) }
        close(number)
    }

    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        Transfer.complete(target.count) { done in
            pread(number, target.baseAddress! + done, target.count - done, off_t(offset + done))
        }
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool {
        Transfer.complete(bytes.count) { done in
            pwrite(number, bytes.baseAddress! + done, bytes.count - done, off_t(offset + done))
        }
    }
}

enum Transfer {
    /// Moves `count` bytes by system calls that may each move fewer, or be interrupted. `step`
    /// makes the call for what is left behind the first `done` bytes.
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

/// A file or device just opened, and what it is.
struct OpenedFile {
    let descriptor: Descriptor
    let isWritable: Bool
    let isDevice: Bool
    /// A device's; 0 for a file.
    let blockSize: Int
    let byteCount: Int

    /// For reading only if it cannot be had for writing. A file open for writing is locked.
    init(path: String, writable: Bool) throws {
        func fail() -> Media.MediaError { .cannotOpen(path, String(cString: strerror(errno))) }
        var number = writable ? open(path, O_RDWR | O_NONBLOCK) : -1
        isWritable = number >= 0
        if number < 0 { number = open(path, O_RDONLY | O_NONBLOCK) }
        guard number >= 0 else { throw fail() }
        var info = stat()
        guard fstat(number, &info) == 0 else {
            let failure = fail()
            close(number)
            throw failure
        }
        let kind = info.st_mode & S_IFMT
        isDevice = kind == S_IFCHR || kind == S_IFBLK
        guard kind == S_IFREG || isDevice else {
            close(number)
            throw Media.MediaError.cannotOpen(path, "Not a regular file or device")
        }
        // Reject pipes without waiting, then retain blocking I/O for supported devices.
        let flags = fcntl(number, F_GETFL)
        guard flags >= 0, fcntl(number, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            let failure = fail()
            close(number)
            throw failure
        }
        descriptor = Descriptor(number, synchronizes: isWritable && !isDevice)
        if isWritable && kind == S_IFREG {
            // Another program may have put a new file in its place before the lock was ours.
            var current = stat()
            guard flock(number, LOCK_EX | LOCK_NB) == 0,
                  stat(path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else {
                throw Media.MediaError.cannotOpen(path, "Disk is in use or changed while opening; try again after first aid finishes")
            }
        }
        (blockSize, byteCount) = isDevice ? Self.geometry(number) : (0, max(0, Int(lseek(number, 0, SEEK_END))))
        guard byteCount > 0 else { throw Media.MediaError.empty(path) }
    }

    /// A device's block size and the bytes a medium in it has; 0 bytes if it does not say.
    private static func geometry(_ number: Int32) -> (blockSize: Int, byteCount: Int) {
        let blockSizeRequest: UInt = 0x4004_6418, blockCountRequest: UInt = 0x4008_6419     // DKIOCGETBLOCKSIZE, DKIOCGETBLOCKCOUNT
        var size: UInt32 = 0, count: UInt64 = 0
        guard ioctl(number, blockSizeRequest, &size) == 0, ioctl(number, blockCountRequest, &count) == 0,
              let blocks = Int(exactly: count) else { return (Int(size), 0) }
        let bytes = blocks.multipliedReportingOverflow(by: DeviceStore.payload(of: Int(size)))
        return (Int(size), bytes.overflow ? 0 : bytes.partialValue)
    }
}

/// A medium in a file.
///
/// The Mac keeps what was read of a file in memory, but what was not yet read costs a wait for
/// its disk, while the guest's processor stands still. A guest reads its files here and there, a few
/// kilobytes at a time, yet mostly near one another. So after the first read in each window of
/// the file the Mac is asked to fetch the rest of the window, which it does while the guest goes
/// on. Nothing is kept here: the bytes always come from the file as it is.
final class FileStore: MediaStore {
    /// Measured on boots from an image not read before: smaller windows wait more often, larger
    /// ones wait no less and fetch much that is not used.
    static let window = 256 << 10

    private let descriptor: Descriptor
    private let byteCount: Int
    /// A bit for each window that has been asked for.
    private let asked: OSAllocatedUnfairLock<[UInt64]>

    init(_ descriptor: Descriptor, byteCount: Int) {
        (self.descriptor, self.byteCount) = (descriptor, byteCount)
        asked = .init(initialState: Array(repeating: 0, count: (byteCount - 1) / Self.window / 64 + 1))
    }

    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        // What is wanted now first: asked for with the rest it would come later.
        guard descriptor.read(into: target, at: offset) else { return false }
        fetchAround(offset..<offset + target.count)
        return true
    }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool { descriptor.write(bytes, at: offset) }

    private func fetchAround(_ range: Range<Int>) {
        for number in range.lowerBound / Self.window...(range.upperBound - 1) / Self.window {
            let bit: UInt64 = 1 << UInt64(number % 64)
            let isNew = asked.withLock { asked in
                defer { asked[number / 64] |= bit }
                return asked[number / 64] & bit == 0
            }
            guard isNew else { continue }
            let start = number * Self.window
            var advice = radvisory(ra_offset: off_t(start), ra_count: Int32(min(Self.window, byteCount - start)))
            _ = fcntl(descriptor.number, F_RDADVISE, &advice)       // only advice: a failure costs nothing
        }
    }
}
