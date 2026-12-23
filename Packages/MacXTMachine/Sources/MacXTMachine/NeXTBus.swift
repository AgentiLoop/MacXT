// The bus of a NeXT board, written from CLEANROOM_SPEC.md (3.1 and 3.2): what answers at
// each address (ROM, main memory, video memory, the memory-write-function aliases, the
// NextBus interface chip, a NeXTdimension board in slot 2, the board's own devices) and
// the rule that keeps device time exact while the CPU runs ahead in batches. Main memory's
// change counters for compiled code are 3.11; the transform of every disk read is 3.13.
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

    // MARK: - Pieces of the map

    /// A run of addresses backed by a byte array.
    private struct Span {
        let first: UInt32
        let bytes: UInt32

        /// Where an access `width` bytes wide lies, when all of it is inside.
        @inline(__always) func index(of address: UInt32, width: UInt32) -> Int? {
            let offset = address &- first
            return offset < bytes && bytes - offset >= width ? Int(offset) : nil
        }

        @inline(__always) func holds(_ address: UInt32) -> Bool { address &- first < bytes }
    }

    /// Big-endian words and longs inside a byte array. The caller has checked the bounds.
    private enum Cells {
        @inline(__always) static func word(in bytes: [UInt8], at index: Int) -> UInt16 {
            bytes.withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt16.self)) }
        }

        @inline(__always) static func long(in bytes: [UInt8], at index: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)) }
        }

        @inline(__always) static func put(_ value: UInt16, in bytes: inout [UInt8], at index: Int) {
            bytes.withUnsafeMutableBytes { $0.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt16.self) }
        }

        @inline(__always) static func put(_ value: UInt32, in bytes: inout [UInt8], at index: Int) {
            bytes.withUnsafeMutableBytes { $0.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt32.self) }
        }
    }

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
    private(set) var ramBytes: [UInt8]
    let ramBanks: RAMBanks
    /// Main memory for a guest patch that says whether it changed anything: the RAM epoch,
    /// which makes every compiled block check its words again, advances only if it did.
    mutating func patchRAM(_ body: (inout [UInt8]) throws -> Bool) rethrows -> Bool {
        let changed = try body(&ramBytes)
        if changed { ramEpoch &+= 1 }
        return changed
    }
    /// Advances whenever RAM may have changed other than by a CPU store.
    private(set) var ramEpoch: UInt32 = 0
    let ramPages: RAMPages
    /// The kernel's low 2 MiB when the screen patches last searched it: only pages stored to
    /// since need searching again.
    var kernelScanned: RAMSnapshot?
    /// The same for the board-speed search (BoardClock.swift): the last one that found no kernel.
    var clockScanned: RAMSnapshot?
    /// `DMAController.memoryStores` when last looked at.
    private var dmaStoresSeen = 0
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
    private var batchDone = 0
    private var batchCaughtUp = 0
    /// Reads of registers that change nothing when read (`readsWithoutSideEffects`), which
    /// answer without ending the batch: the idle-loop detector counts a loop that polls one
    /// as busy, as it did when every such read ended the batch.
    private(set) var sideEffectFreeDeviceReads = 0

    private(set) var memoryWrites = 0
    /// Writes that changed video memory.
    private(set) var videoWrites = 0

    private let mainMemory: Span
    private let lowROM = Span(first: 0, bytes: 0x2_0000)
    private let highROM = Span(first: 0x0100_0000, bytes: 0x2_0000)
    private let videoWindow: Span
    private let videoMask: UInt32
    /// Non-turbo monochrome boards combine writes through aliases of RAM and video memory.
    private let blendsWrites: Bool
    /// Whether NextBus slot space answers on this board, and the interface chip's registers
    /// in board space.
    private let hasSlots: Bool
    private let chipInBoardSpace: Bool
    /// 68040 boards show the device space a second time, a megabyte up.
    private let foldsMirror: Bool

    private var board: BoardRegisters
    var registerAccessObserver: ((RegisterAccess) -> Void)?
    var registerAccessContext: (pc: UInt32, instruction: Int)?

    var inputStatistics: (keyboard: Int, mouse: Int) {
        (board.kms.keyboardWordsReadByGuest, board.kms.mouseWordsReadByGuest)
    }

    /// Record the original CPU width once, not its implementation's byte accesses.
    private mutating func tracedAccess<T: FixedWidthInteger>(at address: UInt32, bytes: Int, write: T? = nil,
        operation: (inout NeXTBus) throws -> T) throws -> T {
        let context = registerAccessContext!
        registerAccessContext = nil
        defer { registerAccessContext = context }
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        let records = (0x0200_0000..<0x0230_0000).contains(device & 0x7FFF_FFFF)
        do {
            let value = try operation(&self)
            if records {
                registerAccessObserver?(RegisterAccess(address: address, instructionAddress: context.pc,
                    instruction: context.instruction, byteCount: bytes, isWrite: write != nil,
                    value: UInt32(truncatingIfNeeded: value), failed: false))
            }
            return value
        } catch {
            if records {
                registerAccessObserver?(RegisterAccess(address: address, instructionAddress: context.pc,
                    instruction: context.instruction, byteCount: bytes, isWrite: write != nil,
                    value: write.map { UInt32(truncatingIfNeeded: $0) } ?? 0, failed: true))
            }
            throw error
        }
    }
    private var chip = InterfaceChip()
    private var timing: BusTiming
    /// A RESET instruction met while device time was behind: done at the next catch-up.
    private var resetOwed = false
    /// Applied to every disk read before the guest sees it (StringTableFix, NeXTdimension screen).
    private let readTransform: (inout Data) -> Void
    /// The same for the PV disk, whose reads are already in main memory.
    private let pvReadTransform: (UnsafeMutableRawBufferPointer) -> Void

    // MARK: - Construction

    init(rom: Data, model: CPUModel = .m68040, machine: MachineType = .cube, turbo requested: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, ramBankMegabytes: [Int]? = nil) throws {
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
                               scsiTargets: targets, floppyDrive: floppyDrive, ramBanks: ramBanks)
    }

var verboseBoot: Bool {
        get { board.rtc.verboseBoot }
        set { board.rtc.verboseBoot = newValue }
    }

    /// The clock chip's 32 RAM bytes (NVStore keeps them in a file between runs).
    var clockRAM: [UInt8] {
        get { board.rtc.clockRAM }
        set { board.rtc.clockRAM = newValue }
    }

    /// The ROM's whole boot command in NVRAM, kernel arguments included ("sd -s").
    var bootCommand: String {
        get { board.rtc.bootCommand }
        set { board.rtc.bootCommand = newValue }
    }

    /// The ROM's boot device in NVRAM: "sd" or "fd" (StartupDisk.bootDrive).
    var bootDrive: String {
        get { board.rtc.bootDrive }
        set { board.rtc.bootDrive = newValue }
    }

    // MARK: - Time

    var baseCPUFrequencyMHz: Int { timing.baseCPUFrequencyMHz }
    /// Board clocks per instruction in use now (the ROM's 4 while the boot ROM runs).
    var clocksPerInstructionInUse: Int { timing.clocksPerInstruction }
    /// The clock this board's processor runs after the boot ROM.
    var cpuFrequencyMHz: Int { Self.cpuFrequencyMHz(turbo: turbo, model: model) }
    /// Guest instructions in a second of device time after the boot ROM.
    var instructionsPerSecond: Int { cpuFrequencyMHz * 1_000_000 / Self.clocksPerInstruction(model: model) }

    /// The processor clock: the 68040 at the real boards' 25 MHz, or 33 MHz on Turbo boards;
    /// the 68060 at 50 MHz, or 66 MHz on Turbo boards. Device time stays real time.
    static func cpuFrequencyMHz(turbo: Bool, model: CPUModel = .m68040) -> Int {
        switch model {
        case .m68040: return turbo ? 33 : 25
        case .m68060: return turbo ? 66 : 50
        }
    }

    /// Board clocks one instruction takes after the boot ROM: 4 for both processors.
    static func clocksPerInstruction(model: CPUModel) -> Int { clocksPerInstruction }

    /// The DSP's clocks per microsecond: the 50 MHz (66 MHz Turbo) it has always been given,
    /// whatever the processor.
    static func dspClockMHz(turbo: Bool) -> Int { turbo ? 66 : 50 }

    /// The clock while the boot ROM runs. The Rev 2.5 ROM's self test times its timer against
    /// the processor and fails with error c3 above 25 MHz; the turbo ROM passes at the full
    /// clock. The ROM always runs at 4 clocks an instruction.
    static func romCPUFrequencyMHz(turbo: Bool, model: CPUModel = .m68040) -> Int {
        turbo ? cpuFrequencyMHz(turbo: true, model: model) : 25
    }

    /// Device time follows the ROM's clock or the full clock from here on.
    mutating func useCPUClock(inROM: Bool) {
        timing.baseCPUFrequencyMHz = inROM ? Self.romCPUFrequencyMHz(turbo: turbo, model: model) : cpuFrequencyMHz
        timing.clocksPerInstruction = inROM ? Self.clocksPerInstruction : Self.clocksPerInstruction(model: model)
    }

    /// Instructions that take at least `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int, turbo: Bool = false, model: CPUModel = .m68040) -> Int {
        let cost = clocksPerInstruction(model: model)
        return (microseconds * cpuFrequencyMHz(turbo: turbo, model: model) + cost - 1) / cost
    }

    /// At the clock in use now (the ROM's while the boot ROM runs).
    func instructions(forMicroseconds microseconds: Int) -> Int {
        let cost = timing.clocksPerInstruction
        return (microseconds * baseCPUFrequencyMHz + cost - 1) / cost
    }

    /// Device time for one instruction.
    mutating func tick() throws {
        try timing.advanceDevicesByOneInstruction(board: &board, ram: &ramBytes)
        noteDMAStores()
    }

    /// DMA wrote RAM since the last look: that is a change the page counters did not see. It
    /// advances the counters of the pages it reached (the span from its first to its last
    /// store), so that only blocks and searches over those pages have to look again.
    @inline(__always) private mutating func noteDMAStores() {
        let stores = board.dma.memoryStores
        guard stores != dmaStoresSeen else { return }
        dmaStoresSeen = stores
        if let span = board.dma.takeStoredSpan() { ramPages.wrote(from: span.lowerBound, count: span.count) } else { ramEpoch &+= 1 }
    }

    /// Instructions that may pass before a device needs more than its clock moved on.
    mutating func quietInstructionCount() -> Int { timing.calmInstructions(board: &board) }

    mutating func advance(instructions count: Int) throws {
        // In a calm no device has a turn, so none has stored anything either.
        if timing.passCalmly(count, board: &board) { return }
        try timing.advance(instructions: count, board: &board, ram: &ramBytes)
        noteDMAStores()
    }

    /// Brings device time up to a batch the CPU has run. A RESET in the batch was its last
    /// instruction: the devices are reset before that instruction's own time passes. Time a
    /// device access already brought forward inside the batch is not passed twice.
    mutating func catchUp(instructions count: Int) throws {
        let owed = count - batchCaughtUp
        batchDone = 0
        batchCaughtUp = 0
        guard resetOwed else { return try advance(instructions: owed) }
        try advance(instructions: owed - 1)
        resetOwed = false
        resetDevices()
        try advance(instructions: 1)
    }

    mutating func resetDevices() {
        guard deviceTimeExact else {
            resetOwed = true
            needsAttention = true
            return
        }
        timing.disturb()
        board.reset()
        pvBlock?.reset()
        chip = InterfaceChip()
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

    /// The CPU, before each instruction of a batch: how many of the batch's are done.
    @inline(__always) mutating func runProgress(_ executed: Int) { batchDone = executed }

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
        return romIndex(address, width: 1) != nil ? .max : nil
    }

    /// Any access to something other than ROM, RAM and video memory begins here. Inside a
    /// batch, device time is first brought up to the instruction making the access, which
    /// is then the batch's last: the access sees exactly what it would one step at a time.
    @inline(__always) private mutating func enterDeviceSpace() throws {
        if !deviceTimeExact { try bringDeviceTimeForward() }
        timing.disturb()
        needsAttention = true
    }

    @inline(never) private mutating func bringDeviceTimeForward() throws {
        try advance(instructions: batchDone - batchCaughtUp)
        batchCaughtUp = batchDone
        deviceTimeExact = true
    }

    /// The event counter's four bytes ($0201A000, also in the mirror): the kernel's
    /// microsecond clock, which its delay loops poll millions of times in a boot.
    static let eventCounterBase: UInt32 = 0x0201_A000
    /// Device time in microseconds, and the event counter as its first byte last latched it.
    var deviceMicroseconds: UInt64 { board.microseconds }
    var eventCounterLatch: UInt32 { board.eventLatch }
    static let interruptStatusBase: UInt32 = 0x0200_7000
    static let interruptMaskBase: UInt32 = 0x0200_7800
    /// The keyboard/mouse/sound chip's sound, input and line status bytes: its data word at
    /// $0200E008–B is not here, since taking it acknowledges the interrupt.
    static let keyboardMouseStatusBase: UInt32 = 0x0200_E000
    static let bmapChipBase: UInt32 = 0x020C_0000
    /// System control register 2: stored bytes (the clock chip's serial data line in byte 2
    /// is stored when written).
    static let systemControl2Base: UInt32 = 0x0200_D000
    /// The optical disk controller's 23 registers, each a stored byte its reading leaves alone.
    static let opticalControllerBase: UInt32 = 0x0201_2000
    /// The hardclock timer's two count bytes: its control byte at $02016004 is not here, since
    /// reading it takes back the timer's interrupt.
    static let hardclockCountBase: UInt32 = 0x0201_6000

    /// Device registers whose reading changes nothing in any device but, for the event
    /// counter, its own latch, which only its own bytes read: the event counter, the interrupt
    /// status and mask, the keyboard/mouse/sound chip's three status bytes, system control
    /// register 2, the optical controller, the hardclock's count, and on the non-turbo boards
    /// the BMAP chip (stored bytes; byte $34 also reflects whether a network is attached,
    /// which changes only between batches). Measured as the most read device registers of a
    /// NeXTSTEP 3.3 boot: the ROM and kernel poll each in a loop.
    @inline(__always) private mutating func readsWithoutSideEffects(_ device: UInt32) -> Bool {
        device &- Self.eventCounterBase < 4
            || device &- Self.interruptStatusBase < 4
            || device &- Self.interruptMaskBase < 4
            || device &- Self.keyboardMouseStatusBase < 3
            || device &- Self.systemControl2Base < 4
            || device &- Self.opticalControllerBase < 23
            || device &- Self.hardclockCountBase < 2
            || (!turbo && (device & 0x7FFF_FFFF) &- Self.bmapChipBase < 0x40)
    }

    /// `width` bytes of such registers, read without ending the CPU's batch. What they answer is a
    /// function of the devices' state, and the devices change only with device time or with a
    /// device access that does change something (which still ends the batch). So once device
    /// time is brought up to the reading instruction the answer is the one a step-by-step run
    /// gives, and nothing a later instruction of the batch sees has changed: the batch was
    /// planned short of every device deadline. Device time stays marked behind, so a later
    /// device access in the batch catches up from here.
    @inline(never) private mutating func readSideEffectFreeDevice(at device: UInt32, width: UInt32) throws -> UInt32 {
        if !deviceTimeExact {
            try advance(instructions: batchDone - batchCaughtUp)
            batchCaughtUp = batchDone
        }
        sideEffectFreeDeviceReads &+= Int(width)
        var value: UInt32 = 0
        for address in device..<device + width {
            let lane = address &- Self.eventCounterBase
            let byte = lane < 4 ? board.eventCounterByte(Int(lane)) : try board.readByteIfMapped(at: address) ?? 0
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    /// Two or four such registers under one access: device time is brought up once, not for
    /// every byte. Nil when any of them is another kind of register. (No two groups of them
    /// touch, so the first and the last byte speak for those between.)
    @inline(__always) private mutating func sideEffectFreeDevice(at address: UInt32, width: UInt32) throws -> UInt32? {
        guard Self.isDeviceSpace(address) else { return nil }
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        guard readsWithoutSideEffects(device), readsWithoutSideEffects(device &+ (width - 1)) else { return nil }
        return try readSideEffectFreeDevice(at: device, width: width)
    }

    /// The 16 MiB the board's devices lie in; no memory of any kind does.
    @inline(__always) private static func isDeviceSpace(_ address: UInt32) -> Bool { address >> 24 == 0x02 }

    /// The board's facts, as read when it was made.
    var facts: BoardFacts { board.facts }

    // MARK: - Interrupts

    var interruptLevel: Int { board.interruptLevel }

    /// The interrupt status word. The devices set and clear its bits and a guest can only read
    /// it; the tests put requests here that no device of theirs would raise.
    var pendingInterruptBits: UInt32 {
        get { board.pendingInterruptBits }
        set {
            timing.disturb()
            board.pendingInterruptBits = newValue
        }
    }
    var scsiServices: Int { board.scsiServices }
    mutating func pendingInterruptLevel() -> Int { board.interruptLevel }

    // MARK: - The DSP, for tests

    var dspBoard: DSPBoard { board.dspBoard }
    /// How many microseconds the DSP may now fall behind the board clock.
    var dspHorizon: Int { board.dspHorizon }
    mutating func setDSPFastPaths(score: Bool, phraseCompiler: Bool) {
        timing.disturb()
        board.dspBoard.setFastPaths(score: score, phraseCompiler: phraseCompiler)
    }

    /// The slot's interrupt line follows the NeXTdimension board's request. No deadline depends
    /// on it, so a calm goes on (this is asked after every one of the board's turns).
    mutating func syncSlotInterrupt() {
        guard let request = dimension?.board.ndIRQ else { return }
        board.remoteInterrupt = request
    }

    // MARK: - The host's side of the devices

    mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) throws {
        timing.disturb()
        try board.key(keycode, modifiers: modifiers, down: down)
    }

    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        timing.disturb()
        board.mouse(dx: dx, dy: dy, left: left, right: right)
    }

    var kmsRecordPending: Bool { board.kmsRecordPending }

    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { board[scsiTarget: id] }
        set {
            var unit = newValue
            unit?.transformRead = readTransform
            timing.disturb()
            board[scsiTarget: id] = unit
        }
    }

    var network: (any NetworkAttachment)? {
        get { board.network }
        set {
            timing.disturb()
            board.network = newValue
        }
    }

    /// Megabits a second.
    var networkSpeed: Int {
        get { board.networkSpeed }
        set {
            timing.disturb()
            board.networkSpeed = newValue
        }
    }

    var floppyHasMedia: Bool? { board.floppyHasMedia }

    mutating func insertFloppy(_ media: Media?) throws {
        timing.disturb()
        try board.insertFloppy(media)
    }

    /// The real-time clock, in seconds since 1970.
    var clockSeconds: Int {
        get { board.clockSeconds }
        set { board.clockSeconds = newValue }
    }

    var soundSink: SoundBuffer? {
        get { board.soundSink }
        set { board.soundSink = newValue }
    }

    var soundOutputRunning: Bool { board.soundOutputRunning }

    var atcFrameCountsEnabled: Bool {
        get { board.atcFrameCounts.enabled }
        set { board.atcFrameCounts.enabled = newValue }
    }

    // MARK: - Picture

    /// Pixels from one row of video memory to the next.
    var rowPixels: Int { BusMemory.rowPixels(color: color, turbo: turbo, screen: screen) }

    /// Bytes of video memory, from its start, that hold the picture on the screen.
    var pictureBytes: Int { min(video.count, BusMemory.pictureBytes(color: color, turbo: turbo, screen: screen)) }

    func rgbaFrame() -> [UInt8] { Self.rgba(video: video, color: color, turbo: turbo, screen: screen) }

    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        BusMemory.rgba(video: video, color: color, turbo: turbo, screen: screen)
    }

    // MARK: - Address decode

    // These change nothing. They are `mutating` so that they are reached in place: asked of the bus by
    // value, the compiler copied all 2 KB of it first, at every access to memory, and the whole
    // machine ran at half its speed.

    @inline(__always) private mutating func ramIndex(of address: UInt32, width: UInt32) -> Int? {
        guard let offset = mainMemory.index(of: address, width: width) else { return nil }
        return ramBanks.isFull ? offset : ramBanks.index(offset: offset, count: Int(width))
    }

    @inline(__always) private mutating func romIndex(_ address: UInt32, width: UInt32) -> Int? {
        lowROM.index(of: address, width: width) ?? highROM.index(of: address, width: width)
    }

    /// An access `width` bytes wide that lies wholly inside video memory.
    @inline(__always) private mutating func videoIndex(_ address: UInt32, width: Int) -> Int? {
        guard videoWindow.holds(address) else { return nil }
        let index = Int(address & videoMask)
        return index + width <= video.count ? index : nil
    }

    @inline(__always) private mutating func blend(at address: UInt32) -> (target: UInt32, function: UInt32)? {
        guard blendsWrites else { return nil }
        return BusMemory.writeFunction(at: address, videoCount: video.count, videoMask: videoMask)
    }

    /// The NeXTdimension board's own address for a host address in its board or slot space
    /// (the board's module says which those are), if the machine has the board.
    @inline(__always) private mutating func slotAddress(_ address: UInt32) -> UInt32? {
        dimension == nil ? nil : DimensionBoard.address(forHost: address)
    }

    /// Notes an access to the board's registers and answers whether it is to the slot's
    /// own interface chip, which is only a byte wide.
    @inline(__always) private mutating func isSlotChip(_ slot: UInt32) -> Bool {
        if DimensionBoard.isRegister(slot) { needsAttention = true }
        return DimensionBoard.isSlotChip(slot)
    }

    /// A host write is about to reach the board: an idling i860 must hear of it.
    @inline(__always) private mutating func wakeSlotBoard() {
        guard dimensionIdle else { return }
        dimension?.hostWillWrite()
        needsAttention = true
        dimensionIdle = false
    }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        guard registerAccessContext != nil else { return try rawByte(at: address) }
        return try tracedAccess(at: address, bytes: 1) { try $0.rawByte(at: address) }
    }

    mutating func readWord(at address: UInt32) throws -> UInt16 {
        guard registerAccessContext != nil else { return try rawWord(at: address) }
        return try tracedAccess(at: address, bytes: 2) { try $0.rawWord(at: address) }
    }

    mutating func longRead(at address: UInt32) throws -> UInt32 {
        guard registerAccessContext != nil else { return try rawLong(at: address) }
        return try tracedAccess(at: address, bytes: 4) { try $0.rawLong(at: address) }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        guard registerAccessContext != nil else { return try rawWriteByte(value, at: address) }
        _ = try tracedAccess(at: address, bytes: 1, write: value) { try $0.rawWriteByte(value, at: address); return value }
    }

    mutating func writeWord(_ value: UInt16, at address: UInt32) throws {
        guard registerAccessContext != nil else { return try rawWriteWord(value, at: address) }
        _ = try tracedAccess(at: address, bytes: 2, write: value) { try $0.rawWriteWord(value, at: address); return value }
    }

    mutating func writeLong(_ value: UInt32, at address: UInt32) throws {
        guard registerAccessContext != nil else { return try rawWriteLong(value, at: address) }
        _ = try tracedAccess(at: address, bytes: 4, write: value) { try $0.rawWriteLong(value, at: address); return value }
    }

    // MARK: - Reads

    private mutating func rawByte(at address: UInt32) throws -> UInt8 {
        if let index = ramIndex(of: address, width: 1) { return ramBytes[index] }
        if Self.isDeviceSpace(address) { return try deviceByte(at: address) }
        if mainMemory.holds(address) { return RAMBanks.emptyByte(at: address) }
        if let index = romIndex(address, width: 1) { return rom[index] }
        if videoWindow.holds(address) { return video[Int(address & videoMask)] }
        if let alias = blend(at: address) { return alias.function == 0 ? 0xFF : 0 }
        if let slot = slotAddress(address) {
            _ = isSlotChip(slot)
            guard let answer = dimension?.board.hostByte(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return answer
        }
        let pvOffset = address &- PVBlockDevice.base
        if pvOffset < PVBlockDevice.registerBytes, let pvBlock {
            try enterDeviceSpace()
            return UInt8(truncatingIfNeeded: pvBlock.readRegister(pvOffset & ~3) >> ((3 - (pvOffset & 3)) * 8))
        }
        return try deviceByte(at: address)
    }

    private mutating func deviceByte(at address: UInt32) throws -> UInt8 {
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        if readsWithoutSideEffects(device) { return UInt8(truncatingIfNeeded: try readSideEffectFreeDevice(at: device, width: 1)) }
        try enterDeviceSpace()
        if let byte = try board.readByteIfMapped(at: device) { return byte }

        let nobody = NeXTBusError(address: address, write: false)
        if BusMemory.absent(device, slots: hasSlots, chipInBoardSpace: chipInBoardSpace) { throw nobody }
        if let register = InterfaceChip.boardRegister(device) {
            guard let byte = chip.boardByte(register) else { throw nobody }
            return byte
        }
        if InterfaceChip.isNextBus(device) {
            guard let register = InterfaceChip.slotRegister(device) else { throw nobody }
            return chip.slotByte(register)
        }
        if BusMemory.undecodedDeviceWindow(device, mirrorsDeviceSpace: foldsMirror) { return 0 }
        throw MachineError.unmapped(address, write: false)
    }

    private mutating func rawWord(at address: UInt32) throws -> UInt16 {
        if let index = ramIndex(of: address, width: 2) { return Cells.word(in: ramBytes, at: index) }
        if let index = romIndex(address, width: 2) { return Cells.word(in: rom, at: index) }
        if let index = videoIndex(address, width: 2) { return Cells.word(in: video, at: index) }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            guard let answer = dimension?.board.readWord(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return answer
        }
        if let answer = try sideEffectFreeDevice(at: address, width: 2) { return UInt16(truncatingIfNeeded: answer) }
        let high = try readByte(at: address)
        return UInt16(high) << 8 | UInt16(try readByte(at: address &+ 1))
    }

    private mutating func rawLong(at address: UInt32) throws -> UInt32 {
        if let index = ramIndex(of: address, width: 4) { return Cells.long(in: ramBytes, at: index) }
        if let index = romIndex(address, width: 4) { return Cells.long(in: rom, at: index) }
        if let index = videoIndex(address, width: 4) { return Cells.long(in: video, at: index) }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            guard let answer = dimension?.board.longRead(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return answer
        }
        if let answer = try sideEffectFreeDevice(at: address, width: 4) { return answer }
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        if board.readDMALong(at: device) != nil {
            try enterDeviceSpace()
            if let register = board.readDMALong(at: device) { return register }
        }
        let high = try readWord(at: address)
        return UInt32(high) << 16 | UInt32(try readWord(at: address &+ 2))
    }

    // MARK: - Writes

    /// Decode an entire alias write once. Boundary crossings keep the ordered byte path.
    private mutating func writeBlend(_ value: UInt32, at address: UInt32, width: Int) -> Bool {
        guard let alias = blend(at: address),
              let last = blend(at: address &+ UInt32(width - 1)),
              last.function == alias.function,
              last.target == alias.target &+ UInt32(width - 1) else { return false }
        if let index = ramIndex(of: alias.target, width: UInt32(width)) {
            ramPages.wrote(index, width: width)
            ramBytes.withUnsafeMutableBufferPointer { bytes in
                for lane in 0..<width {
                    let new = UInt8(truncatingIfNeeded: value >> ((width - lane - 1) * 8))
                    bytes[index + lane] = BusMemory.combinedByte(old: bytes[index + lane], new: new, function: alias.function)
                }
            }
        } else if let index = videoIndex(alias.target, width: width) {
            var changed = 0
            var combined: UInt32 = 0
            for lane in 0..<width {
                let old = video[index + lane]
                let new = UInt8(truncatingIfNeeded: value >> ((width - lane - 1) * 8))
                let byte = BusMemory.combinedByte(old: old, new: new, function: alias.function)
                combined = combined << 8 | UInt32(byte)
                if old != byte { changed += 1 }
            }
            if changed != 0 {
                if width == 2 { Cells.put(UInt16(truncatingIfNeeded: combined), in: &video, at: index) }
                else { Cells.put(combined, in: &video, at: index) }
                videoWrites &+= changed
            }
        } else {
            return false
        }
        memoryWrites &+= width
        return true
    }

    private mutating func rawWriteByte(_ value: UInt8, at address: UInt32) throws {
        if let index = ramIndex(of: address, width: 1) {
            ramBytes[index] = value
            ramPages.wrote(index, width: 1)
            memoryWrites &+= 1
            return
        }
        if mainMemory.holds(address) { return }
        if romIndex(address, width: 1) != nil { throw MachineError.readOnly(address) }
        if videoWindow.holds(address) {
            let index = Int(address & videoMask)
            if video[index] != value {
                video[index] = value
                videoWrites &+= 1
            }
            memoryWrites &+= 1
            return
        }
        if let alias = blend(at: address) {
            let lying = try readByte(at: alias.target)
            try writeByte(BusMemory.combinedByte(old: lying, new: value, function: alias.function), at: alias.target)
            return
        }
        if let slot = slotAddress(address) {
            wakeSlotBoard()
            _ = isSlotChip(slot)
            guard dimension?.board.setHostByte(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            memoryWrites &+= 1
            return
        }
        try setDeviceByte(value, at: address)
    }

    private mutating func setDeviceByte(_ value: UInt8, at address: UInt32) throws {
        try enterDeviceSpace()
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        if try board.writeByteIfMapped(value, at: device) { return }

        let nobody = NeXTBusError(address: address, write: true)
        if BusMemory.absent(device, slots: hasSlots, chipInBoardSpace: chipInBoardSpace) { throw nobody }
        if let register = InterfaceChip.boardRegister(device) {
            chip.setBoardByte(value, register)
            return
        }
        if InterfaceChip.isNextBus(device) {
            guard let register = InterfaceChip.slotRegister(device) else { throw nobody }
            chip.setSlotByte(value, register)
            return
        }
        if BusMemory.undecodedDeviceWindow(device, mirrorsDeviceSpace: foldsMirror) { return }
        throw MachineError.unmapped(address, write: true)
    }

    private mutating func rawWriteWord(_ value: UInt16, at address: UInt32) throws {
        if let index = ramIndex(of: address, width: 2) {
            Cells.put(value, in: &ramBytes, at: index)
            ramPages.wrote(index, width: 2)
            memoryWrites &+= 1
            return
        }
        if let index = videoIndex(address, width: 2) {
            if Cells.word(in: video, at: index) != value {
                Cells.put(value, in: &video, at: index)
                videoWrites &+= 1
            }
            memoryWrites &+= 1
            return
        }
        if writeBlend(UInt32(value), at: address, width: 2) { return }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            wakeSlotBoard()
            guard dimension?.board.writeWord(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            memoryWrites &+= 1
            return
        }
        try writeByte(UInt8(truncatingIfNeeded: value >> 8), at: address)
        try writeByte(UInt8(truncatingIfNeeded: value), at: address &+ 1)
    }

    private mutating func rawWriteLong(_ value: UInt32, at address: UInt32) throws {
        if let index = ramIndex(of: address, width: 4) {
            Cells.put(value, in: &ramBytes, at: index)
            ramPages.wrote(index, width: 4)
            memoryWrites &+= 1
            return
        }
        if let index = videoIndex(address, width: 4) {
            if Cells.long(in: video, at: index) != value {
                Cells.put(value, in: &video, at: index)
                videoWrites &+= 1
            }
            memoryWrites &+= 1
            return
        }
        if writeBlend(value, at: address, width: 4) { return }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            wakeSlotBoard()
            guard dimension?.board.writeLong(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            memoryWrites &+= 1
            return
        }
        let pvOffset = address &- PVBlockDevice.base
        if pvOffset < PVBlockDevice.registerBytes, pvOffset % 4 == 0, let pvBlock {
            try enterDeviceSpace()
            // Through `ramBytes`, not `ram`: a read into memory marks the pages it filled
            // rather than advancing the RAM epoch, which every compiled block and the kernel
            // patches' search would then have to answer with a full pass over memory.
            let banks = ramBanks
            let mapping: ((UInt32) -> Int?)? = banks.isFull ? nil : { address in
                banks.index(offset: Int(address &- Self.ramBase))
            }
            pvBlock.writeRegister(value, at: pvOffset, ram: &ramBytes, ramBase: Self.ramBase, ramIndex: mapping)
            if pvOffset == 36, value == 1, pvBlock.completed > 0 {
                var offset: UInt32 = 0
                while offset < pvBlock.completed {
                    let address = pvBlock.address + offset
                    let count = min(pvBlock.completed - offset, 0x1000 - (address & 0xFFF))
                    if let index = ramIndex(of: address, width: count) {
                        ramPages.wrote(from: index, count: Int(count))
                    }
                    offset += count
                }
                memoryWrites &+= 1
            }
            return
        }
        if try setDeviceLong(value, at: BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)) { return }
        try writeWord(UInt16(truncatingIfNeeded: value >> 16), at: address)
        try writeWord(UInt16(truncatingIfNeeded: value), at: address &+ 2)
    }

    /// The registers that take a long whole: DMA, the turbo ADB, and the data ports of the
    /// keyboard/mouse/sound chip and the printer. Answers whether one of them took it.
    private mutating func setDeviceLong(_ value: UInt32, at device: UInt32) throws -> Bool {
        if (0x0200_0000...0x022F_FFFF).contains(device) { try enterDeviceSpace() }
        if try board.writeDMALong(value, at: device) { return true }
        if try board.writeADBLong(value, at: device) { return true }
        if device == 0x0200_E004 {
            try board.writeKMSData(value)
            return true
        }
        guard device == 0x0200_F004 else { return false }
        try board.writePrinterData(value)
        return true
    }
}
