// A medium put together from stretches of another and bytes of its own, for a disc that has to
// be shown to the guest in another order than it is in. AppleCDLayout.swift makes one.
// Manual: none; MacXT's own.
import Foundation

struct LaidOutStore: MediaStore {
    enum Piece {
        case bytes(Data)
        case zeros(Int)
        /// A stretch of the medium it is laid out from. What that does not have reads as 0.
        case source(Range<Int>)

        var count: Int {
            switch self {
            case let .bytes(data): data.count
            case let .zeros(count): count
            case let .source(range): range.count
            }
        }
    }

    private let pieces: [Piece]
    /// Where each piece begins, and the last one ends.
    private let starts: [Int]
    private let base: any MediaStore
    private let baseBytes: Int

    var byteCount: Int { starts.last! }

    init(_ pieces: [Piece], over base: any MediaStore, of baseBytes: Int) {
        self.pieces = pieces.filter { $0.count > 0 }
        starts = self.pieces.reduce(into: [0]) { $0.append($0.last! + $1.count) }
        (self.base, self.baseBytes) = (base, baseBytes)
    }

    func read(into target: UnsafeMutableRawBufferPointer, at offset: Int) -> Bool {
        var number = piece(at: offset), done = 0
        while done < target.count {
            let inside = offset + done - starts[number], size = min(pieces[number].count - inside, target.count - done)
            let part = UnsafeMutableRawBufferPointer(rebasing: target[done..<done + size])
            switch pieces[number] {
            case let .bytes(data):
                data.copyBytes(to: part, from: data.startIndex + inside..<data.startIndex + inside + size)
            case .zeros:
                part.initializeMemory(as: UInt8.self, repeating: 0)
            case let .source(range):
                let at = range.lowerBound + inside, there = max(0, min(size, baseBytes - at))
                if there > 0, !base.read(into: UnsafeMutableRawBufferPointer(rebasing: part[..<there]), at: at) { return false }
                UnsafeMutableRawBufferPointer(rebasing: part[there...]).initializeMemory(as: UInt8.self, repeating: 0)
            }
            done += size
            number += 1
        }
        return true
    }

    /// The piece `offset` lies in: the last that begins at it or before.
    private func piece(at offset: Int) -> Int {
        var low = 0, high = pieces.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
