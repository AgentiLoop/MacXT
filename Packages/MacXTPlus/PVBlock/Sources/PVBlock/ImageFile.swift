// The disk image behind the PV disk: opening it, its lock, and bytes at a place in it. From
// CLEANROOM_SPEC.md, 3.1 and 3.5.
// Manual: none; macOS's open(2), flock(2), pread(2) and pwrite(2).

import Darwin
import Foundation

final class ImageFile: Sendable {
    static let sectorBytes = 512
    let descriptor: Int32
    let sectors: UInt32

    init(url: URL, writable: Bool, locking: Bool) throws {
        descriptor = open(url.path, (writable ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw PVBlockDevice.Failure.system(errno) }
        var info = stat(), failure: PVBlockDevice.Failure?
        if fstat(descriptor, &info) != 0 || info.st_mode & S_IFMT != S_IFREG || info.st_size <= 0
            || info.st_size % off_t(Self.sectorBytes) != 0 || info.st_size / off_t(Self.sectorBytes) > off_t(Int32.max) {
            failure = .invalidImage
        } else if locking, flock(descriptor, (writable ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0 {
            failure = .inUse
        }
        sectors = failure == nil ? UInt32(info.st_size / off_t(Self.sectorBytes)) : 0
        // A class that throws here is let go of, and `deinit` closes the file.
        if let failure { throw failure }
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    /// Has the Mac write what it holds of the file to its disk.
    func flush() -> Bool {
        while fsync(descriptor) != 0 { if errno != EINTR { return false } }
        return true
    }

    /// Moves bytes between the image and `memory`, and answers how many it was: fewer if the image
    /// ends or fails there.
    func transfer(_ memory: UnsafeMutableRawBufferPointer, sector: UInt32, writing: Bool) -> Int {
        let place = off_t(sector) * off_t(Self.sectorBytes)
        var done = 0
        while done < memory.count {
            let rest = memory.baseAddress! + done, count = memory.count - done
            let moved = writing ? pwrite(descriptor, rest, count, place + off_t(done)) : pread(descriptor, rest, count, place + off_t(done))
            if moved < 0 && errno == EINTR { continue }
            guard moved > 0 else { break }
            done += moved
        }
        return done
    }
}
