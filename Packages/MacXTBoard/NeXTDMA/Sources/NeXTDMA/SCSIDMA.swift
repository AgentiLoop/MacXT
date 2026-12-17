// Manual: NetBSD sys/arch/next68k/dev/nextdmareg.h (SCSI channel); partial-burst behaviour is
//   [compat] in this package's CLEANROOM_SPEC.md.

struct SCSIBurst {
    var offset = 0
    var ready = false
    var toMemory = false
    private var bytes: [UInt8] = []
    private var head = 0

    init() {}
    var count: Int { bytes.count - head }
    var isEmpty: Bool { count == 0 }
    var first: UInt8? { isEmpty ? nil : bytes[head] }
    var fill: Int { offset + count }

    mutating func restart(offset: Int) {
        bytes.removeAll(keepingCapacity: true)
        head = 0
        self.offset = offset
        ready = false
    }
    mutating func settleIfEmpty() {
        if isEmpty { restart(offset: 0) }
    }
    mutating func append(_ byte: UInt8) {
        if head > 0 && head * 2 >= bytes.count {
            bytes.removeFirst(head)
            head = 0
        }
        bytes.append(byte)
    }
    mutating func appendWord(_ ram: [UInt8], at: Int) {
        for index in at..<(at + 4) { append(ram[index]) }
    }
    mutating func pad(to n: Int) {
        while count < n { append(0) }
    }
    mutating func removeFirst() -> UInt8 {
        precondition(!isEmpty)
        let byte = bytes[head]
        head += 1
        return byte
    }
    mutating func moveWord(into ram: inout [UInt8], at: Int) {
        for index in at..<(at + 4) { ram[index] = removeFirst() }
    }
}
