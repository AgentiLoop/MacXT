// The bus of a NeXT board, written from CLEANROOM_SPEC.md (3.1 and 3.2): what answers at
// each address (ROM, main memory, video memory, the memory-write-function aliases, the
// NextBus interface chip, a NeXTdimension board in slot 2, the board's own devices) and
// the rule that keeps device time exact while the CPU runs ahead in batches.
// Manual: NetBSD sys/arch/next68k/include/cpu.h (device register addresses); MC68040UM
//   section 7 (bus operation).

import EmulatorAudio
import EmulatorMedia
import Foundation
import GuestPatches
import GuestScreen
import M68K
import MB8795Ethernet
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

    /// The NextBus interface chip of the CPU board: a control long and an ID long in board
    /// space, and the slot registers at the top of slot 0.
    private struct InterfaceChip {
        static let boardSpace = Span(first: 0x0202_0000, bytes: 0x1_0000)

        var control: UInt32 = 0
        var identity: UInt32 = 0
        var irqMask: UInt8 = 0

        /// Byte `lane` (0 = most significant) of a long.
        private static func lane(_ lane: UInt32, of long: UInt32) -> UInt8 {
            UInt8(truncatingIfNeeded: long >> ((3 - lane) * 8))
        }

        private static func setLane(_ lane: UInt32, of long: inout UInt32, to value: UInt8) {
            let shift = (3 - lane) * 8
            long = long & ~(0xFF << shift) | UInt32(value) << shift
        }

        /// A byte of board space; nil where nothing answers.
        func boardByte(_ offset: UInt32) -> UInt8? {
            offset < 4 ? Self.lane(offset, of: control) : nil
        }

        /// Answers whether anything took the byte.
        mutating func setBoardByte(_ value: UInt8, _ offset: UInt32) -> Bool {
            switch offset {
            case 0..<4: Self.setLane(offset, of: &control, to: value)
            case 4..<8: Self.setLane(offset - 4, of: &identity, to: value)
            default: return false
            }
            return true
        }

        /// A slot register: the interrupt status always reads clear.
        func slotByte(_ register: Int) -> UInt8 {
            switch register {
            case 12: irqMask
            case 16...28 where register % 4 == 0: Self.lane(UInt32(register / 4) - 4, of: identity)
            default: 0
            }
        }

        mutating func setSlotByte(_ value: UInt8, _ register: Int) -> Bool {
            switch register {
            case 12: irqMask = value
            case 13, 14, 15: break
            default: return false
            }
            return true
        }
    }

    // MARK: - State

    let rom: [UInt8]
    let color: Bool
    let turbo: Bool
    let screen: ScreenSize
    /// Main memory. Anything that changes it through this property (DMA, the PV disk, guest
    /// patches, tests) advances `ramEpoch`; the CPU's own stores go to `ramBytes` and advance
    /// the written page's counter in `ramPages` instead.
    var ram: [UInt8] {
        get { ramBytes }
        _modify { ramEpoch &+= 1; yield &ramBytes }
    }
    private(set) var ramBytes: [UInt8]
    /// Advances whenever RAM may have changed other than by a CPU store.
    private(set) var ramEpoch: UInt32 = 0
    let ramPages: RAMPages
    /// `DMAController.memoryStores` when last looked at.
    private var dmaStoresSeen = 0
    /// Offset in RAM of `machine_slot[0]`, once its clock has been rewritten.
    var boardClock: Int?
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
    /// 68040 boards show the device space a second time, a megabyte up.
    private let foldsMirror: Bool

    private var board: BoardRegisters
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
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false) throws {
        let turbo = requested || machine.isTurbo
        let color = machine.isColor
        guard rom.count == 0x1_0000 || rom.count == 0x2_0000 else { throw MachineError.invalidROM(rom.count) }
        guard model == .m68040 else { throw MachineError.needs68040 }

        var targets = scsiTargets
        if let dimensionROM {
            guard !color, model == .m68040 else { throw MachineError.needsCube }
            dimension = NeXTdimension.Dimension(rom: dimensionROM, screen: dimensionScreen)
        }
        // The Window Server's driver learns the board's screen as it comes off the disk.
        let boardScreen = dimensionROM != nil && dimensionScreen != .standard ? dimensionScreen : nil
        readTransform = { data in
            StringTableFix.apply(to: &data)
            if let boardScreen { DimensionBoard.describingScreen(boardScreen, inDriver: &data) }
        }
        pvReadTransform = { bytes in
            StringTableFix.apply(to: bytes)
            guard let boardScreen else { return }
            var data = Data(bytes)
            DimensionBoard.describingScreen(boardScreen, inDriver: &data)
            bytes.copyBytes(from: data)
        }
        for id in targets.keys { targets[id]?.transformRead = readTransform }

        let megabyte = 1 << 20
        let image = [UInt8](rom) + [UInt8](repeating: 0, count: 0x2_0000 - rom.count)
        ramBytes = [UInt8](repeating: 0, count: (turbo ? 128 : color ? 32 : 64) * megabyte)
        ramPages = RAMPages(bytes: ramBytes.count)
        if screen == .standard {
            self.rom = image
            video = [UInt8](repeating: 0, count: color ? 2 * megabyte : megabyte / 4)
        } else {
            guard model == .m68040 else { throw MachineError.screenUnsupported }
            self.rom = try Self.describingScreen(screen, rom: image, turbo: turbo, color: color)
            video = [UInt8](repeating: 0, count: Self.videoMemoryBytes(screen, color: color, turbo: turbo))
        }

        self.color = color
        self.turbo = turbo
        self.screen = screen
        mainMemory = Span(first: Self.ramBase, bytes: UInt32(ramBytes.count))
        videoMask = UInt32(video.count - 1)
        if turbo {
            videoWindow = Span(first: 0x0C00_0000, bytes: 0x0100_0000)
        } else if color {
            videoWindow = Span(first: 0x2C00_0000, bytes: 0x0100_0000)
        } else {
            videoWindow = Span(first: Self.videoBase, bytes: UInt32(video.count))
        }
        blendsWrites = !turbo && !color
        foldsMirror = model == .m68040
        timing = BusTiming(baseCPUFrequencyMHz: Self.cpuFrequencyMHz(turbo: turbo))
        board = BoardRegisters(color: color, turbo: turbo, screen: screen, rom: self.rom,
                               scsiTargets: targets, floppyDrive: floppyDrive)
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
    var instructionsPerSecond: Int { Self.cpuFrequencyMHz(turbo: turbo) * 1_000_000 / Self.clocksPerInstruction }

    /// The board clock MacXT runs: 50 MHz equivalent, or 66 MHz on Turbo boards (real boards
    /// ran at 25 and 33). Device time stays real time; the guest gets more instructions per microsecond.
    static func cpuFrequencyMHz(turbo: Bool) -> Int { turbo ? 66 : 50 }

    /// The clock while the boot ROM runs. The Rev 2.5 ROM's self test times its timer against
    /// the processor and fails with error c3 above 25 MHz; the turbo ROM passes at full speed.
    static func romCPUFrequencyMHz(turbo: Bool) -> Int { turbo ? cpuFrequencyMHz(turbo: true) : 25 }

    /// Device time follows the ROM's clock or the full clock from here on.
    mutating func useCPUClock(inROM: Bool) {
        timing.baseCPUFrequencyMHz = inROM ? Self.romCPUFrequencyMHz(turbo: turbo) : Self.cpuFrequencyMHz(turbo: turbo)
    }

    /// Instructions that take at least `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int, turbo: Bool = false) -> Int {
        let cost = clocksPerInstruction
        return (microseconds * cpuFrequencyMHz(turbo: turbo) + cost - 1) / cost
    }

    /// At the clock in use now (the ROM's while the boot ROM runs).
    func instructions(forMicroseconds microseconds: Int) -> Int {
        let cost = Self.clocksPerInstruction
        return (microseconds * baseCPUFrequencyMHz + cost - 1) / cost
    }

    /// Device time for one instruction.
    mutating func tick() throws {
        try timing.tick(board: &board, ram: &ramBytes)
        noteDMAStores()
    }

    /// DMA wrote RAM since the last look: that is a change the page counters did not see.
    @inline(__always) private mutating func noteDMAStores() {
        let stores = board.dma.memoryStores
        if stores != dmaStoresSeen { dmaStoresSeen = stores; ramEpoch &+= 1 }
    }

    /// Instructions that may pass before a device needs more than its clock moved on.
    mutating func quietInstructionCount() -> Int { timing.quietInstructions(board.outlook) }

    mutating func advance(instructions count: Int) throws {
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
        board.reset()
        pvBlock?.reset()
        chip = InterfaceChip()
    }

    /// The CPU, before each instruction of a batch: how many of the batch's are done.
    @inline(__always) mutating func runProgress(_ executed: Int) { batchDone = executed }

    /// For compiled code (M68K's `codeVersion`): RAM pages by the RAM epoch and the page's
    /// write counter, ROM as never changing; nil for everything else.
    @inline(__always) mutating func codeVersion(at address: UInt32) -> UInt64? {
        if let index = mainMemory.index(of: address, width: 1) {
            return UInt64(ramEpoch) << 32 | UInt64(ramPages[index >> RAMPages.shift])
        }
        return romIndex(address, width: 1) != nil ? .max : nil
    }

    /// Any access to something other than ROM, RAM and video memory begins here. Inside a
    /// batch, device time is first brought up to the instruction making the access, which
    /// is then the batch's last: the access sees exactly what it would one step at a time.
    @inline(__always) private mutating func enterDeviceSpace() throws {
        if !deviceTimeExact { try bringDeviceTimeForward() }
        needsAttention = true
    }

    @inline(never) private mutating func bringDeviceTimeForward() throws {
        try advance(instructions: batchDone - batchCaughtUp)
        batchCaughtUp = batchDone
        deviceTimeExact = true
    }

    // MARK: - Interrupts

    var interruptLevel: Int { board.interruptLevel }
    var scsiServices: Int { board.scsiServices }
    mutating func pendingInterruptLevel() -> Int { board.interruptLevel }

    /// The slot's interrupt line follows the NeXTdimension board's request.
    mutating func syncSlotInterrupt() {
        guard let request = dimension?.board.ndIRQ else { return }
        board.remoteInterrupt = request
    }

    // MARK: - The host's side of the devices

    mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) throws {
        try board.key(keycode, modifiers: modifiers, down: down)
    }

    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        board.mouse(dx: dx, dy: dy, left: left, right: right)
    }

    var kmsRecordPending: Bool { board.kmsRecordPending }

    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { board[scsiTarget: id] }
        set {
            var unit = newValue
            unit?.transformRead = readTransform
            board[scsiTarget: id] = unit
        }
    }

    var network: (any NetworkAttachment)? {
        get { board.network }
        set { board.network = newValue }
    }

    /// Megabits a second.
    var networkSpeed: Int {
        get { board.networkSpeed }
        set { board.networkSpeed = newValue }
    }

    var floppyHasMedia: Bool? { board.floppyHasMedia }

    mutating func insertFloppy(_ media: Media?) throws { try board.insertFloppy(media) }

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
    var rowPixels: Int { BusMemory.rowPixels(turbo: turbo, screen: screen) }

    /// Bytes of video memory, from its start, that hold the picture on the screen.
    var pictureBytes: Int { min(video.count, BusMemory.pictureBytes(color: color, turbo: turbo, screen: screen)) }

    func rgbaFrame() -> [UInt8] { Self.rgba(video: video, color: color, turbo: turbo, screen: screen) }

    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        BusMemory.rgba(video: video, color: color, turbo: turbo, screen: screen)
    }

    // MARK: - Address decode

    @inline(__always) private func romIndex(_ address: UInt32, width: UInt32) -> Int? {
        lowROM.index(of: address, width: width) ?? highROM.index(of: address, width: width)
    }

    /// An access `width` bytes wide that lies wholly inside video memory.
    @inline(__always) private func videoIndex(_ address: UInt32, width: Int) -> Int? {
        guard videoWindow.holds(address) else { return nil }
        let index = Int(address & videoMask)
        return index + width <= video.count ? index : nil
    }

    @inline(__always) private func blend(at address: UInt32) -> (target: UInt32, function: UInt32)? {
        guard blendsWrites else { return nil }
        return BusMemory.writeFunction(at: address, videoCount: video.count, videoMask: videoMask)
    }

    /// The NeXTdimension board's own address for a host address in its board or slot space.
    @inline(__always) private func slotAddress(_ address: UInt32) -> UInt32? {
        guard dimension != nil else { return nil }
        if address >> 28 == 0x2 { return address | 0xF000_0000 }
        if address >> 24 == 0xF2 { return address | 0x0F00_0000 }
        return nil
    }

    /// Notes an access to the board's registers and answers whether it is to the slot's
    /// own interface chip, which is only a byte wide.
    @inline(__always) private mutating func isSlotChip(_ slot: UInt32) -> Bool {
        if slot >= 0xFF00_0000 { needsAttention = true }
        return slot >= 0xFFFF_FFE8
    }

    /// A host write is about to reach the board: an idling i860 must hear of it.
    @inline(__always) private mutating func wakeSlotBoard() {
        guard dimensionIdle else { return }
        needsAttention = true
        dimensionIdle = false
    }

    // MARK: - Reads

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        if let index = mainMemory.index(of: address, width: 1) { return ramBytes[index] }
        if let index = romIndex(address, width: 1) { return rom[index] }
        if videoWindow.holds(address) { return video[Int(address & videoMask)] }
        if let alias = blend(at: address) { return alias.function == 0 ? 0xFF : 0 }
        if let slot = slotAddress(address) {
            let answer = isSlotChip(slot) ? dimension?.board.nbicRead(slot) : dimension?.board.readByte(at: slot)
            guard let answer else { throw NeXTBusError(address: address, write: false) }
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
        try enterDeviceSpace()
        let device = BusMemory.deviceAddress(address, mirrorsDeviceSpace: foldsMirror)
        if let byte = try board.readByteIfMapped(at: device) { return byte }

        let nobody = NeXTBusError(address: address, write: false)
        if BusMemory.absent(device, color: color, turbo: turbo) { throw nobody }
        if InterfaceChip.boardSpace.holds(device) {
            guard let byte = chip.boardByte(device & 0xFFFF) else { throw nobody }
            return byte
        }
        if let slotSpace = BusMemory.nextBusRegister(at: device) {
            guard let register = slotSpace else { throw nobody }
            return chip.slotByte(register)
        }
        if BusMemory.undecodedDeviceWindow(device, mirrorsDeviceSpace: foldsMirror) { return 0 }
        throw MachineError.unmapped(address, write: false)
    }

    mutating func readWord(at address: UInt32) throws -> UInt16 {
        if let index = mainMemory.index(of: address, width: 2) { return Cells.word(in: ramBytes, at: index) }
        if let index = romIndex(address, width: 2) { return Cells.word(in: rom, at: index) }
        if let index = videoIndex(address, width: 2) { return Cells.word(in: video, at: index) }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            guard let answer = dimension?.board.readWord(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return answer
        }
        let high = try readByte(at: address)
        return UInt16(high) << 8 | UInt16(try readByte(at: address &+ 1))
    }

    mutating func longRead(at address: UInt32) throws -> UInt32 {
        if let index = mainMemory.index(of: address, width: 4) { return Cells.long(in: ramBytes, at: index) }
        if let index = romIndex(address, width: 4) { return Cells.long(in: rom, at: index) }
        if let index = videoIndex(address, width: 4) { return Cells.long(in: video, at: index) }
        if let slot = slotAddress(address), !isSlotChip(slot) {
            guard let answer = dimension?.board.longRead(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return answer
        }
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
        if let index = mainMemory.index(of: alias.target, width: UInt32(width)) {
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

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        if let index = mainMemory.index(of: address, width: 1) {
            ramBytes[index] = value
            ramPages.wrote(index, width: 1)
            memoryWrites &+= 1
            return
        }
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
            if isSlotChip(slot) {
                guard dimension?.board.nbicWrite(value, slot) == true else { throw NeXTBusError(address: address, write: true) }
            } else {
                guard dimension?.board.writeByte(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            }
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
        if BusMemory.absent(device, color: color, turbo: turbo) { throw nobody }
        if InterfaceChip.boardSpace.holds(device) {
            guard chip.setBoardByte(value, device & 0xFFFF) else { throw nobody }
            return
        }
        if let slotSpace = BusMemory.nextBusRegister(at: device) {
            guard let register = slotSpace, chip.setSlotByte(value, register) else { throw nobody }
            return
        }
        if BusMemory.undecodedDeviceWindow(device, mirrorsDeviceSpace: foldsMirror) { return }
        throw MachineError.unmapped(address, write: true)
    }

    mutating func writeWord(_ value: UInt16, at address: UInt32) throws {
        if let index = mainMemory.index(of: address, width: 2) {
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

    mutating func writeLong(_ value: UInt32, at address: UInt32) throws {
        if let index = mainMemory.index(of: address, width: 4) {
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
            pvBlock.writeRegister(value, at: pvOffset, ram: &ram, ramBase: Self.ramBase)
            if pvOffset == 36, value == 1, pvBlock.completed > 0 { memoryWrites &+= 1 }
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
        guard device & 0xF == 4 else { return false }
        switch device >> 12 {
        case 0x0200E: try board.writeKMSData(value)
        case 0x0200F: try board.writePrinterData(value)
        default: return false
        }
        return true
    }
}
