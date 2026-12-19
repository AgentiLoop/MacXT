// What differs between the NeXT CPU boards MacXT builds, as one value a machine reads when it
// is made. The values themselves are in the NeXTcube and NeXTstation modules. Written from
// this module's CLEANROOM_SPEC.md (Part 3).
// Manual: none for the type, which is MacXT's own. Where each board's values come from is
//   said with the values, in the NeXTcube and NeXTstation modules' CLEANROOM_SPEC.md.

/// The facts of one CPU board. A machine reads them once, at construction, into its own
/// state; nothing on the path of an emulated instruction asks this type anything.
public struct BoardFacts: Equatable, Sendable {
    /// What paces the 68 Hz vertical retrace interrupt.
    public enum RetraceSource: Equatable, Sendable {
        /// The video channel of the DMA chip.
        case videoDMA
        /// The turbo boards' memory controller.
        case memoryController
        /// The colour board's video command byte, armed for one interrupt at a time.
        case colorVideo
    }

    /// The board as the menus show it.
    public let boardName: String
    /// 12-bit colour video (16 bits a pixel) instead of 2-bit gray.
    public let color: Bool
    public let turbo: Bool
    /// The clock of the real board's 68040.
    public let boardMHz: Int

    // Memory
    public let mainMemoryBytes: Int
    /// How the board's ROM writes that memory down in the clock chip's RAM (bytes 10 and 11).
    public let memoryCode: UInt16
    /// Video memory for the standard 1120 × 832 screen.
    public let videoMemoryBytes: Int
    /// Where video memory answers, and over how many bytes; nil = exactly the video memory
    /// (a longer window shows the memory again and again).
    public let videoAddress: UInt32
    public let videoWindowBytes: UInt32?
    /// Pixels from one row of video memory to the next on the standard screen.
    public let standardRowPixels: Int
    /// Writes through aliases of main and video memory combine with what is there.
    public let blendsWrites: Bool

    // NextBus
    /// The board has NextBus slots: slot space answers and a NeXTdimension can be fitted.
    public let hasNextBusSlots: Bool
    /// The interface chip's control and ID registers answer in the board's device space.
    public let chipInBoardSpace: Bool

    // Registers
    public let systemControl1: UInt32
    /// System control register 2 after a reset, most significant byte first.
    public let scr2Reset: UInt32
    /// What registers 3 and 6 of the floppy controller's block read: the board's identity.
    public let floppyRegister3: UInt8
    public let floppyRegister6: UInt8
    /// The revision the keyboard, mouse and sound chip reports.
    public let kmsRevision: UInt8
    public let retraceSource: RetraceSource

    public init(boardName: String, color: Bool, turbo: Bool, boardMHz: Int,
                mainMemoryBytes: Int, memoryCode: UInt16, videoMemoryBytes: Int, videoAddress: UInt32, videoWindowBytes: UInt32?,
                standardRowPixels: Int, blendsWrites: Bool, hasNextBusSlots: Bool, chipInBoardSpace: Bool,
                systemControl1: UInt32, scr2Reset: UInt32,
                floppyRegister3: UInt8, floppyRegister6: UInt8, kmsRevision: UInt8, retraceSource: RetraceSource) {
        self.boardName = boardName
        self.color = color
        self.turbo = turbo
        self.boardMHz = boardMHz
        self.mainMemoryBytes = mainMemoryBytes
        self.memoryCode = memoryCode
        self.videoMemoryBytes = videoMemoryBytes
        self.videoAddress = videoAddress
        self.videoWindowBytes = videoWindowBytes
        self.standardRowPixels = standardRowPixels
        self.blendsWrites = blendsWrites
        self.hasNextBusSlots = hasNextBusSlots
        self.chipInBoardSpace = chipInBoardSpace
        self.systemControl1 = systemControl1
        self.scr2Reset = scr2Reset
        self.floppyRegister3 = floppyRegister3
        self.floppyRegister6 = floppyRegister6
        self.kmsRevision = kmsRevision
        self.retraceSource = retraceSource
    }

    /// Pixels from the start of video memory to the end of the last one shown, for a picture
    /// `width` × `height` whose rows lie `rowPixels` apart.
    public static func shownPixels(rowPixels: Int, width: Int, height: Int) -> Int {
        height > 0 ? (height - 1) * rowPixels + width : 0
    }
}
