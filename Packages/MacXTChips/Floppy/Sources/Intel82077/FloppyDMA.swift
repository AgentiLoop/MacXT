// The board's DMA channel as the controller uses it during a transfer. CLEANROOM_SPEC.md, Part 2.

public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws

    /// The same two for up to sixteen bytes at a time. The controller is asked for as many as there
    /// is room for, and answers with those and their count; it is offered bytes and their count,
    /// and answers how many it took. A channel that moves only single bytes need not have them.
    mutating func floppyToMemory(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws
}

public extension FloppyDMA {
    mutating func floppyToMemory(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8], interrupts: inout UInt32) throws {
        try floppyToMemory(nextByte: {
            let next = nextBytes(1)
            return next.count > 0 ? next.bytes[0] : nil
        }, ram: &ram, interrupts: &interrupts)
    }
    mutating func floppyFromMemory(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws {
        try floppyFromMemory(accept: { acceptBytes(SIMD16(repeating: $0), 1) == 1 }, ram: ram, interrupts: &interrupts)
    }
}
