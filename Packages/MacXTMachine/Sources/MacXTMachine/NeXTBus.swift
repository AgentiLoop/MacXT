// The bus of a NeXT board: what it is made of and how it is made, main memory and the counts
// that tell whether it changed. What answers at an address is BusAccess.swift, the board's
// devices DeviceAccess.swift, device time BusTime.swift, the host's side BusHost.swift.
// Written from CLEANROOM_SPEC.md (3.1, 3.2.1). Main memory's change counters for compiled code
// are 3.11; the transform of every disk read is 3.13.
// Manual: NetBSD sys/arch/next68k/include/cpu.h (device register addresses); MC68040UM
//   section 7 (bus operation).

import EmulatorAudio
import EmulatorMedia
import Foundation
import GuestPatches
import GuestScreen
import M68K
import MB8795Ethernet
import NeXTBoardFacts
import NeXTDMA
import NeXTDSP
import NeXTInterfaceChip
import NeXTdimension
import PVBlock
import SCSITargetKit

struct NeXTBus: M68KBus {
    // MARK: - Fixed facts of the memory map

    static let ramBase: UInt32 = 0x0400_0000
    static let videoBase: UInt32 = 0x0B00_0000
    static let videoWidth = 1120
    static let videoHeight = 832
    /// Bytes in a row of monochrome video memory.
    static let videoStride = 288
    /// Pixels in a row of video memory, of which `videoWidth` are shown.
    static let colorVideoStride = 1152

    /// The CPU core is untimed: an instruction is worth this many board clocks.
    static let clocksPerInstruction = 4

    // MARK: - State

    let rom: [UInt8]
    let color: Bool
    let turbo: Bool
    /// The processor: the 68060 runs at a higher clock than the 68040 (`cpuFrequencyMHz`).
    let model: CPUModel
    let screen: ScreenSize
    /// Main memory. Anything that changes it through this property (DMA, the PV disk, guest
    /// patches, tests) advances `ramEpoch`; the CPU's own stores go to `ramBytes` and advance
    /// the written page's counter in `ramPages` instead.
    var ram: [UInt8] {
        get { ramBytes }
        _modify { ramEpoch &+= 1; yield &ramBytes }
    }
    var ramBytes: [UInt8]
    let ramBanks: RAMBanks
    /// Main memory for a guest patch that says whether it changed anything: the RAM epoch,
    /// which makes every compiled block check its words again, advances only if it did.
    mutating func patchRAM(_ body: (inout [UInt8]) throws -> Bool) rethrows -> Bool {
        let changed = try body(&ramBytes)
        if changed { ramEpoch &+= 1 }
        return changed
    }
    /// Advances whenever RAM may have changed other than by a CPU store.
    var ramEpoch: UInt32 = 0
    let ramPages: RAMPages
    /// The kernel's low 2 MiB when the screen patches last searched it: only pages stored to
    /// since need searching again.
    var kernelScanned: RAMSnapshot?
    /// The same for the board-speed search (BoardClock.swift): the last one that found no kernel.
    var clockScanned: RAMSnapshot?
    /// `DMAController.memoryStores` when last looked at.
    var dmaStoresSeen = 0
    /// Offset in RAM of `machine_slot[0]`, once its clock has been rewritten.
    var boardClock: Int?
    /// Offsets in RAM of the 68060 names changed so far (ProcessorName.swift).
    var processorNameDigits: [Int] = []
    /// Main memory when the 68060 name search last ran: only pages stored to since are
    /// searched again.
    var processorNameScanned: RAMSnapshot?
    /// The PV disk, if the machine has one. Its reads pass through the same guest patches as
    /// SCSI reads do.
    var pvBlock: PVBlockDevice? {
        didSet { pvBlock?.transformRead = pvReadTransform }
    }
    var video: [UInt8]

    /// The board in slot 2, if the machine has one.
    var dimension: NeXTdimension.Dimension?
    /// Set by the machine while the i860 idles: the first host write to the board then ends
    /// the CPU's batch, so the board wakes on time.
    var dimensionIdle = false

    /// The 68040 core ends its batch after the instruction that set this.
    var needsAttention = false
    /// False while the CPU runs a batch ahead of device time.
    var deviceTimeExact = true
    /// Instructions of the running batch that are done, and how many of them device time
    /// has already been moved over (by a device access inside the batch).
    var batchDone = 0
    var batchCaughtUp = 0
    /// Reads of registers that change nothing when read (`readsWithoutSideEffects`), which
    /// answer without ending the batch: the idle-loop detector counts a loop that polls one
    /// as busy, as it did when every such read ended the batch.
    var sideEffectFreeDeviceReads = 0

    var memoryWrites = 0
    /// Writes that changed video memory.
    var videoWrites = 0

    let mainMemory: Span
    let videoWindow: Span
    let videoMask: UInt32
    /// Non-turbo monochrome boards combine writes through aliases of RAM and video memory.
    let blendsWrites: Bool
    /// Whether NextBus slot space answers on this board, and the interface chip's registers
    /// in board space.
    let hasSlots: Bool
    let chipInBoardSpace: Bool
    /// 68040 boards show the device space a second time, a megabyte up.
    let foldsMirror: Bool

    var board: BoardRegisters
    var registerAccessObserver: ((RegisterAccess) -> Void)?
    var registerAccessContext: (pc: UInt32, instruction: Int)?

    var inputStatistics: (keyboard: Int, mouse: Int) {
        (board.kms.keyboardWordsReadByGuest, board.kms.mouseWordsReadByGuest)
    }

    var chip = InterfaceChip()
    var timing: BusTiming
    /// A RESET instruction met while device time was behind: done at the next catch-up.
    var resetOwed = false
    /// Applied to every disk read before the guest sees it (StringTableFix, NeXTdimension screen).
    let readTransform: (inout Data) -> Void
    /// The same for the PV disk, whose reads are already in main memory.
    private let pvReadTransform: (UnsafeMutableRawBufferPointer) -> Void

    // MARK: - Construction

    init(rom: Data, model: CPUModel = .m68040, machine: MachineType = .cube, turbo requested: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, opticalDrive: Bool = false, ramBankMegabytes: [Int]? = nil) throws {
        // What this board has and where: the board's own module says (NeXTcube, NeXTstation).
        let facts = MachineType(color: machine.isColor, turbo: requested || machine.isTurbo).facts
        let (color, turbo) = (facts.color, facts.turbo)
        ramBanks = try RAMBanks(megabytes: ramBankMegabytes, color: color, turbo: turbo)
        guard rom.count == 0x1_0000 || rom.count == 0x2_0000 else { throw MachineError.invalidROM(rom.count) }
        guard model.fits68040Board else { throw MachineError.needs68040 }

        var targets = scsiTargets
        if let dimensionROM {
            do {
                dimension = try NeXTdimension.Dimension.fitted(rom: dimensionROM, screen: dimensionScreen,
                                                               hasSlots: facts.hasNextBusSlots)
                dimension?.instructionsPerMicrosecond = Self.cpuFrequencyMHz(turbo: turbo, model: model)
            } catch is DimensionUnfit {
                throw MachineError.needsCube
            }
        }
        // The Window Server's driver learns the board's screen as it comes off the disk.
        let boardScreen = dimensionROM != nil && dimensionScreen != .standard ? dimensionScreen : nil
        readTransform = { data in
            StringTableFix.apply(to: &data)
            if let boardScreen { DimensionBoard.describingScreen(boardScreen, inDriver: &data) }
        }
        pvReadTransform = { bytes in
            StringTableFix.apply(to: bytes)
            if let boardScreen { DimensionBoard.describingScreen(boardScreen, inDriver: bytes) }
        }
        for id in targets.keys { targets[id]?.transformRead = readTransform }

        let image = [UInt8](rom) + [UInt8](repeating: 0, count: 0x2_0000 - rom.count)
        ramBytes = [UInt8](repeating: 0, count: facts.mainMemoryBytes)
        ramPages = RAMPages(bytes: ramBytes.count)
        if screen == .standard {
            self.rom = image
            video = [UInt8](repeating: 0, count: facts.videoMemoryBytes)
        } else {
            guard model.fits68040Board else { throw MachineError.screenUnsupported }
            self.rom = try Self.describingScreen(screen, rom: image, turbo: turbo, color: color)
            video = [UInt8](repeating: 0, count: Self.videoMemoryBytes(screen, color: color, turbo: turbo))
        }

        self.color = color
        self.turbo = turbo
        self.model = model
        self.screen = screen
        mainMemory = Span(first: Self.ramBase, bytes: UInt32(ramBytes.count))
        videoMask = UInt32(video.count - 1)
        videoWindow = Span(first: facts.videoAddress, bytes: facts.videoWindowBytes ?? UInt32(video.count))
        blendsWrites = facts.blendsWrites
        hasSlots = facts.hasNextBusSlots
        chipInBoardSpace = facts.chipInBoardSpace
        foldsMirror = model.fits68040Board
        timing = BusTiming(baseCPUFrequencyMHz: Self.cpuFrequencyMHz(turbo: turbo, model: model),
                           clocksPerInstruction: Self.clocksPerInstruction(model: model))
        board = BoardRegisters(color: color, turbo: turbo, screen: screen,
                               scsiTargets: targets, floppyDrive: floppyDrive, opticalDrive: opticalDrive, ramBanks: ramBanks)
    }

    /// What tells whether memory, or what else the processor can read without a device's
    /// knowing, may have changed: every count only ever goes up.
    struct Changes: Equatable {
        fileprivate let memoryWrites: Int
        fileprivate let sideEffectFreeDeviceReads: Int
        fileprivate let ramEpoch: UInt32
        fileprivate let dmaStores: Int
        /// The NeXTdimension's: its i860 stores to memory the processor can read.
        fileprivate let boardActivity: Int

        /// The processor stored nothing and read no device in between. (What a device stored in
        /// main memory is no doing of the processor's.)
        func madeNoAccess(since before: Changes) -> Bool {
            memoryWrites == before.memoryWrites && sideEffectFreeDeviceReads == before.sideEffectFreeDeviceReads
        }
    }

    var changes: Changes {
        mutating get {
            Changes(memoryWrites: memoryWrites, sideEffectFreeDeviceReads: sideEffectFreeDeviceReads, ramEpoch: ramEpoch,
                    dmaStores: dmaStoresSeen, boardActivity: dimension?.board.activity ?? 0)
        }
    }

    /// Main memory for compiled code to read and write itself (M68K `M68KDirectMemory`): a
    /// store there needs nothing but its bytes, its page's counter and `memoryWrites`, which
    /// `noteDirectStores` brings up to date. Video memory and everything else go through the
    /// bus. The address is fetched for every run, so it is that of the array as it stands.
    mutating func directMemory() -> M68KDirectMemory? {
        guard ramBanks.isFull else { return nil }
        let base = ramBytes.withUnsafeMutableBytes { $0.baseAddress }
        guard let base else { return nil }
        return M68KDirectMemory(base: base, physicalStart: Self.ramBase, bytes: UInt32(ramBytes.count),
                                pageCounters: ramPages.counts)
    }

    mutating func noteDirectStores(_ count: Int) { memoryWrites &+= count }

    /// For compiled code (M68K's `codeVersion`): RAM pages by the RAM epoch and the page's
    /// write counter, ROM as never changing; nil for everything else.
    @inline(__always) mutating func codeVersion(at address: UInt32) -> UInt64? {
        if let index = ramIndex(of: address, width: 1) {
            return UInt64(ramEpoch) << 32 | UInt64(ramPages[index >> RAMPages.shift])
        }
        return romIndex(of: address) != nil ? .max : nil
    }
}
