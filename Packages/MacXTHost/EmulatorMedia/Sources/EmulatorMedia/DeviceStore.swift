// A medium in a drive of the Mac's, read through its raw device; and the sectors of a CD whose
// drive hands them over raw. From CLEANROOM_II.md, sections 4.2, 4.4 and 4.6.
// Manual: none held; the raw sector is laid out as section 4.6 has it.
import Foundation
import os

/// A device moves whole blocks only, and the Mac keeps nothing of what is read from a raw one:
/// without a store of our own every few kilobytes would be a journey of the drive's head. So
/// it is read a window at a time, and the windows used last are kept. That is safe because
/// nothing here writes to a device, and a disc that is changed is another medium.
final class DeviceStore: MediaStore {
    static let windowBytes = 128 << 10, windowsKept = 8

    private struct Window {
        let number: Int
        let bytes: Data
    }

    private let blockSize: Int
    /// Bytes of the medium in a block.
    private let payload: Int
    private let blocksPerWindow: Int
    private let blockCount: Int
    /// Reads whole blocks, from a byte offset of the device's.
    private let fetch: @Sendable (UnsafeMutableRawBufferPointer, Int) -> Bool
    /// The one used last at the end.
    private let windows = OSAllocatedUnfairLock<[Window]>(initialState: [])

    static func payload(of blockSize: Int) -> Int { blockSize == RawSector.size ? RawSector.payload : blockSize }

    convenience init(_ descriptor: Descriptor, blockSize: Int, byteCount: Int) {
        self.init(blockSize: blockSize, byteCount: byteCount) { descriptor.read(into: $0, at: $1) }
    }

    init(blockSize: Int, byteCount: Int, fetch: @escaping @Sendable (UnsafeMutableRawBufferPointer, Int) -> Bool) {
        self.blockSize = blockSize
        self.fetch = fetch
        payload = Self.payload(of: blockSize)
        blocksPerWindow = max(1, Self.windowBytes / payload)
        blockCount = byteCount / payload
    }

    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        let span = blocksPerWindow * payload
        var done = 0
        while done < target.count {
            let at = offset + done, inside = at % span, size = min(span - inside, target.count - done)
            let part = UnsafeMutableRawBufferPointer(rebasing: target[done..<done + size])
            if let window = window(at / span) {
                window.copyBytes(to: part, from: inside..<inside + size)
            } else {
                // Something in the window cannot be read. It need not be what is asked for.
                let first = at / payload, last = (at + size - 1) / payload
                guard let blocks = blocks(first..<last + 1) else { return false }
                let skip = at - first * payload
                blocks.copyBytes(to: part, from: skip..<skip + size)
            }
            done += size
        }
        return true
    }

    private func window(_ number: Int) -> Data? {
        let kept = windows.withLock { windows -> Data? in
            guard let place = windows.lastIndex(where: { $0.number == number }) else { return nil }
            let window = windows.remove(at: place)
            windows.append(window)
            return window.bytes
        }
        if let kept { return kept }
        let first = number * blocksPerWindow
        guard let bytes = blocks(first..<min(first + blocksPerWindow, blockCount)) else { return nil }
        windows.withLock { windows in
            if windows.count == Self.windowsKept { windows.removeFirst() }
            windows.append(Window(number: number, bytes: bytes))
        }
        return bytes
    }

    /// What the medium has in these blocks.
    private func blocks(_ blocks: Range<Int>) -> Data? {
        var raw = Data(count: blocks.count * blockSize)
        guard raw.withUnsafeMutableBytes({ fetch($0, blocks.lowerBound * blockSize) }) else { return nil }
        return blockSize == RawSector.size ? RawSector.userData(in: raw, skip: 0, count: blocks.count * payload) : raw
    }
}

enum RawSector {
    static let size = 2352
    static let payload = 2048
    static let header = 16
    static let sync: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0]

    /// `count` bytes of user data from the `skip`th on, of the whole sectors in `raw`; nil if one of
    /// them, asked for or not, is no mode 1 sector. What no sector has stays 0.
    static func userData(in raw: Data, skip: Int, count: Int) -> Data? {
        var output = Data(count: count)
        let valid = output.withUnsafeMutableBytes { output in
            raw.withUnsafeBytes { raw in
                for sector in 0..<raw.count / size {
                    let start = sector * size
                    // The synchronization bytes as two numbers.
                    guard UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: start, as: UInt64.self)) == 0x00FF_FFFF_FFFF_FFFF,
                          UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: start + 8, as: UInt32.self)) == 0xFFFF_FF00,
                          raw[start + 15] == 1 else { return false }
                    let lower = max(skip, sector * payload), upper = min(skip + count, (sector + 1) * payload)
                    guard lower < upper else { continue }
                    let source = start + header + lower - sector * payload
                    UnsafeMutableRawBufferPointer(rebasing: output[lower - skip..<upper - skip])
                        .copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[source..<source + upper - lower]))
                }
                return true
            }
        }
        return valid ? output : nil
    }
}
