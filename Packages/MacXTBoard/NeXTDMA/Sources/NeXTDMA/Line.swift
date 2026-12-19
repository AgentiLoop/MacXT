// The quad longword a channel holds between a device and memory: NeXT's dma.h has a buffer end
// on a quad longword, and the channel writes memory a line at a time. CLEANROOM_SPEC.md, 3.10.

/// Up to 16 bytes, taken from the front.
struct Line {
    private var bytes = [UInt8](repeating: 0, count: 16)
    private var head = 0, tail = 0

    var count: Int { tail - head }
    var isEmpty: Bool { head == tail }
    var first: UInt8? { isEmpty ? nil : bytes[head] }

    mutating func empty() { head = 0; tail = 0 }

    mutating func append(_ byte: UInt8) {
        if tail == bytes.count { compact() }
        bytes[tail] = byte
        tail += 1
    }

    mutating func dropFirst() {
        head += 1
        if head == tail { empty() }
    }

    /// Zeros after the bytes held, up to `count`.
    mutating func pad(to count: Int) {
        while self.count < count { append(0) }
    }

    /// Puts the first `count` bytes into `ram` at `offset` and drops them.
    mutating func take(_ count: Int, into ram: inout [UInt8], at offset: Int) {
        for index in 0..<count { ram[offset + index] = bytes[head + index] }
        head += count
        if head == tail { empty() }
    }

    /// The bytes of a line read from memory, after what it holds.
    mutating func fill(from source: ArraySlice<UInt8>) {
        for byte in source { append(byte) }
    }

    private mutating func compact() {
        for index in 0..<count { bytes[index] = bytes[head + index] }
        tail -= head
        head = 0
    }
}
