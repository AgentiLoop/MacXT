// Diagnostic bus records. These describe CPU accesses, not DMA or debugger reads.

public struct RegisterAccess: Equatable {
    public let address: UInt32
    public let instructionAddress: UInt32
    /// Completed instructions before the access's instruction starts.
    public let instruction: Int
    public let byteCount: Int
    public let isWrite: Bool
    public let value: UInt32
    /// The access threw; the original error is still passed to the CPU.
    public let failed: Bool
}
