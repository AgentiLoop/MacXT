// Clean-room NeXT system bus: ROM/RAM/video maps, NBIC, NeXTdimension slot, device dispatch
// and device-time exactness, written from CLEANROOM_SPEC.md (3.1, 3.2) only.

import EmulatorAudio
import EmulatorMedia
import MB8795Ethernet
import NeXTdimension
import class NeXTdimension.Dimension
import SCSITargetKit
import Foundation
import M68K

/// Physical memory. The non-turbo monochrome boards have four 16 MiB RAM banks, 256 KiB
/// of two-bit video memory at $0B000000 and the memory-write-function aliases. The color
/// station has four 8 MiB banks and 2 MiB of 16-bit video memory at $2C000000, repeating
/// through $2CFFFFFF, with no aliases, NBIC or NextBus: every other address outside its
/// device bank is a bus error. Turbo boards have four 32 MiB banks and their video memory
/// repeating from $0C000000 through $0CFFFFFF, no aliases and no NBIC.
struct NeXTBus: M68KBus {
    static let ramBase: UInt32 = 0x0400_0000
    static let videoBase: UInt32 = 0x0B00_0000
    static let videoWidth = 1120
    static let videoHeight = 832
    static let videoStride = 288
    /// Pixels in one row of non-turbo color video memory; the first 1120 are shown.
    static let colorVideoStride = 1152
    let rom: [UInt8]
    let color: Bool
    let turbo: Bool
    let speed: MachineSpeed
    let screen: ScreenSize
    var ram: [UInt8]
    var video: [UInt8]
    private let ramEnd: UInt32
    private let videoRange: Range<UInt32>
    private let videoMask: UInt32
    private let hasWriteFunctions: Bool
    private var board: BoardRegisters
    // Every machine except the 68030 NeXT Computer maps the 128 KiB device bank again at
    // $02100000 (the BMAP boards).
    private let mirrorsDeviceSpace: Bool
    // NBIC at $02020000–$0202FFFF, mapped on every non-Station machine. No documented
    // reset value for it is held by this project, so these registers start at zero.
    private var nbicControl: UInt32 = 0
    private var nbicID: UInt32 = 0
    // CPU-board slot registers. The interrupt status always reads
    // clear.
    private var nbicInterruptMask: UInt8 = 0
    /// The NeXTdimension board in slot 2, if one is installed: slot space $F2000000 and
    /// board space $20000000.
    var dimension: Dimension?
    /// True while the board's i860 idles: it then stays so until its interrupt pin
    /// changes or the host writes to the board, which is why such a write ends the
    /// host's batch of instructions (`needsAttention`). Kept by `NeXTMachine`.
    // True while the board's i860 sits in its idle loop. The first host write to the
    // board's memory ends the batch so that the board is brought up to date and sees it;
    // the writes that follow do not, since the board is no longer idle as far as this
    // batch is concerned. Without that, a window server filling the board's memory
    // single-stepped the host, one instruction at a time, for every pixel it wrote.
    var dimensionIdle = false

    var interruptLevel: Int { board.interruptLevel }

    // The two questions the machine asks before every batch of instructions, as
    // mutating methods: asked of a class's stored structure, a mutating method works
    // on it in place, where a getter that is not inlined is handed a copy of all of it.
    mutating func pendingInterruptLevel() -> Int { board.interruptLevel }
    mutating func quietInstructionCount() -> Int { quietInstructions }

    /// Brings the slots' interrupt request to the host up to date with the board.
    mutating func syncSlotInterrupt() {
        if let interrupt = dimension?.board.hostInterrupt { board.remoteInterrupt = interrupt }
    }

    /// The board's own address for a host address in its slot or board space.
    @inline(__always) private func dimensionAddress(_ address: UInt32) -> UInt32? {
        guard dimension != nil else { return nil }
        if address >> 28 == 2 { return address | 0xF000_0000 }
        if address >> 24 == 0xF2 { return address | 0x0F00_0000 }
        return nil
    }

    /// The last 24 bytes of slot space are the board's NBIC registers; a host access to
    /// anything but the board's memory may change what it requests of either processor.
    @inline(__always) private mutating func dimensionRegister(_ address: UInt32) -> Bool {
        if address >= 0xFF00_0000 { needsAttention = true }
        return address >= 0xFFFF_FFE8
    }


    private mutating func dimensionReadByte(_ address: UInt32, host: UInt32) throws -> UInt8 {
        guard dimensionRegister(address) else {
            guard let value = dimension?.board.readByte(at: address) else { throw NeXTBusError(address: host, write: false) }
            return value
        }
        guard let value = dimension?.board.nbicRead(address) else { throw NeXTBusError(address: host, write: false) }
        return value
    }

    private mutating func dimensionWriteByte(_ value: UInt8, _ address: UInt32, host: UInt32) throws {
        if dimensionIdle { needsAttention = true; dimensionIdle = false }
        guard dimensionRegister(address) else {
            guard dimension?.board.writeByte(value, at: address) != nil else { throw NeXTBusError(address: host, write: true) }
            return
        }
        guard dimension?.board.nbicWrite(value, address) == true else { throw NeXTBusError(address: host, write: true) }
    }

    /// Set by every access that is not to ROM, RAM or video memory: the only accesses
    /// that can change which interrupt is pending. See `M68KBus`.
    var needsAttention = false
    /// False while the CPU runs a batch of instructions that the devices have not been
    /// advanced for yet. An access to a device then throws `DeviceTimeStale` before it
    /// has any effect; the machine brings the devices up to date and runs that
    /// instruction again on its own, so that it meets them at the exact time.
    var deviceTimeExact = true
    struct DeviceTimeStale: Error {}
    /// Counts the writes to RAM and video memory, and those that change video memory.
    /// The ROM rewrites the same screen without a pause for a guest second after its video
    /// memory test; counting those writes kept the test pattern on show all that time.
    private(set) var memoryWrites = 0
    private(set) var videoWrites = 0
    // The CPU's RESET arrived during such a batch; `catchUp` applies it.
    private var resetDeferred = false

    @inline(__always) private mutating func touchDevice() throws {
        if !deviceTimeExact { throw DeviceTimeStale() }
        needsAttention = true
    }

    // Device time is counted in board CPU clocks (25 MHz, or 33 MHz on Turbo).
    // The CPU core is untimed, so
    // every instruction counts as 4 clocks. The figure comes from the Rev 2.5 v66 ROM:
    // its delay(n) at $010024CC spins (n − 3) × 6.25 DBF iterations, and its event-counter
    // test ($01003C7E) requires delay(1000) to last 899–1100 µs. That puts a DBF at
    // 3.6–4.4 clocks. It is an assumption for all instructions, not a measured average.
    static let clock = M68KClock.mhz25
    static let clocksPerInstruction = 4
    static let clocksPerMicrosecond = Int(clock.hertz / 1_000_000)
    var baseCPUFrequencyMHz: Int { turbo ? 33 : 25 }
    var cpuFrequencyMHz: Int { baseCPUFrequencyMHz * speed.rawValue }
    var instructionsPerSecond: Int { cpuFrequencyMHz * 1_000_000 / Self.clocksPerInstruction }

    func instructions(forMicroseconds microseconds: Int) -> Int {
        Self.instructions(forMicroseconds: microseconds, speed: speed, turbo: turbo)
    }

    private var timing: BusTiming

    /// The instructions that span `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int, speed: MachineSpeed = .normal, turbo: Bool = false) -> Int {
        let clocks = speed.deviceClocksPerInstruction
        return (microseconds * (turbo ? 33 : 25) + clocks - 1) / clocks
    }

    mutating func tick() throws { try timing.tick(board: &board, ram: &ram) }
    var quietInstructions: Int { timing.quietInstructions(board: board) }
    mutating func advance(instructions count: Int) throws { try timing.advance(instructions: count, board: &board, ram: &ram) }

    /// Advances device time for a batch of `count` instructions the CPU has run. A RESET
    /// instruction ends a batch: the devices are reset at its place, before its own tick.
    mutating func catchUp(instructions count: Int) throws {
        guard resetDeferred else { return try advance(instructions: count) }
        resetDeferred = false
        try advance(instructions: count - 1)
        resetDevices()
        try advance(instructions: 1)
    }

    /// `scsiTargets` maps SCSI IDs 0–6 to attached devices. `turbo` makes the machine its
    /// turbo counterpart: a NeXTcube Turbo or a NeXTstation Turbo Color.
    /// `dimensionROM` installs a NeXTdimension board with that EEPROM image in slot 2.
    /// `floppyDrive` connects a floppy disk drive (68040 boards only).
    init(rom: Data, model: CPUModel = .m68040, machine: MachineType = .cube, turbo requested: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, speed: MachineSpeed = .normal) throws {
        let turbo = requested || machine.isTurbo
        self.speed = speed
        timing = BusTiming(speed: speed, baseCPUFrequencyMHz: turbo ? 33 : 25)
        guard rom.count == 64 * 1024 || rom.count == 128 * 1024 else { throw MachineError.invalidROM(rom.count) }
        guard (machine == .cube && !turbo) || model == .m68040 else { throw MachineError.needs68040 }
        var scsiTargets = scsiTargets
        if let dimensionROM {
            guard !machine.isColor, model == .m68040 else { throw MachineError.needsCube }
            dimension = Dimension(rom: dimensionROM, screen: dimensionScreen)
            // Scale the board's processor and its RAM/VRAM work, not its retrace clock.
            dimension?.instructionsPerMicrosecond *= speed.rawValue
            // The host's driver for the board is read from a disk.
            if dimensionScreen != .standard {
                for id in scsiTargets.keys {
                    scsiTargets[id]?.transformRead = { data in
                        DimensionBoard.describingScreen(dimensionScreen, inDriver: &data)
                    }
                }
            }
        }
        // A 64 KiB image occupies the lower half of the allocated ROM aperture.
        let image = Array(rom) + [UInt8](repeating: 0, count: 128 * 1024 - rom.count)
        color = machine.isColor
        self.turbo = turbo
        self.screen = screen
        ram = [UInt8](repeating: 0, count: (turbo ? 128 : color ? 32 : 64) * 1024 * 1024)
        // What is changed for another screen was read from the 68040 boards' ROMs.
        guard screen == .standard || model == .m68040 else { throw MachineError.screenUnsupported }
        if screen == .standard {
            self.rom = image
            video = [UInt8](repeating: 0, count: color ? 2 * 1024 * 1024 : 256 * 1024)
        } else {
            self.rom = try Self.describingScreen(screen, rom: image, turbo: turbo, color: color)
            video = [UInt8](repeating: 0, count: Self.videoMemoryBytes(screen, color: color, turbo: turbo))
        }
        ramEnd = Self.ramBase + UInt32(ram.count)
        videoMask = UInt32(video.count - 1)
        videoRange = turbo ? 0x0C00_0000..<0x0D00_0000
            : color ? 0x2C00_0000..<0x2D00_0000 : Self.videoBase..<Self.videoBase + UInt32(video.count)
        hasWriteFunctions = !color && !turbo
        board = BoardRegisters(model: model, color: color, turbo: turbo, screen: screen, rom: self.rom,
                               scsiTargets: scsiTargets, floppyDrive: floppyDrive)
        mirrorsDeviceSpace = model == .m68040
    }

    private func undecodedDeviceWindow(_ address: UInt32) -> Bool {
        BusMemory.undecodedDeviceWindow(address, mirrorsDeviceSpace: mirrorsDeviceSpace)
    }

    private func deviceAddress(_ address: UInt32) -> UInt32 {
        BusMemory.deviceAddress(address, mirrorsDeviceSpace: mirrorsDeviceSpace)
    }

    /// A host key press or release; see `KMS.key`.
    mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) throws {
        try board.key(keycode, modifiers: modifiers, down: down)
    }

    /// Host mouse movement and button state; see `KMS.mouse`.
    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        board.mouse(dx: dx, dy: dy, left: left, right: right)
    }

    /// True while the guest has not yet read the last keyboard or mouse record.
    var keyboardMouseRecordPending: Bool { board.keyboardMouseRecordPending }

    /// The device at a SCSI ID. Reading it tells whether a drive holds a disc; inserting
    /// or ejecting one is done on a copy that is then stored back.
    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { board[scsiTarget: id] }
        set { board[scsiTarget: id] = newValue }
    }

    /// The network on the Ethernet connector: twisted pair on the 68040 boards, thin wire
    /// on the 68030 board. Nil leaves the connector empty.
    var network: (any NetworkAttachment)? {
        get { board.network }
        set { board.network = newValue }
    }

    /// The Ethernet link's speed in megabits a second (`Ethernet.speeds`); 10 unless set.
    var networkSpeed: Int {
        get { board.networkSpeed }
        set { board.networkSpeed = newValue }
    }

    /// Whether the floppy drive holds a disk; nil without a drive.
    var floppyHasMedia: Bool? { board.floppyHasMedia }

    /// Puts a disk in the floppy drive, or with nil takes it out.
    mutating func insertFloppy(_ media: Media?) throws { try board.insertFloppy(media) }

    /// The clock chip's time; see `BoardRegisters.clockSeconds`.
    var clockSeconds: Int {
        get { board.clockSeconds }
        set { board.clockSeconds = newValue }
    }

    /// Receives the sound the guest plays; nil discards it.
    var soundSink: SoundBuffer? {
        get { board.soundSink }
        set { board.soundSink = newValue }
    }

    /// True while the guest's sound output is running.
    var soundOutputActive: Bool { board.soundOutputActive }

    /// The ATC frame count compatibility filter (not hardware): see `ATCFrameCounts`.
    var atcFrameCountsEnabled: Bool {
        get { board.atcFrameCounts.enabled }
        set { board.atcFrameCounts.enabled = newValue }
    }

    mutating func resetDevices() {
        if !deviceTimeExact {
            resetDeferred = true
            needsAttention = true
            return
        }
        board.reset()
        nbicControl = 0
        nbicID = 0
        nbicInterruptMask = 0
    }

    private func nextBusRegister(at address: UInt32) -> Int?? { BusMemory.nextBusRegister(at: address) }

    private func writeFunction(at address: UInt32) -> (target: UInt32, function: UInt32)? {
        BusMemory.writeFunction(at: address, videoCount: video.count, videoMask: videoMask)
    }

    private func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        BusMemory.combinedByte(old: old, new: new, function: function)
    }

    private func absent(_ device: UInt32) -> Bool { BusMemory.absent(device, color: color, turbo: turbo) }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        if address < 0x0002_0000 { return rom[Int(address)] }
        if (0x0100_0000..<0x0102_0000).contains(address) { return rom[Int(address - 0x0100_0000)] }
        if (Self.ramBase..<ramEnd).contains(address) { return ram[Int(address - Self.ramBase)] }
        if videoRange.contains(address) { return video[Int(address & videoMask)] }
        if hasWriteFunctions, let alias = writeFunction(at: address) { return alias.function == 0 ? 0xFF : 0 }
        if let slot = dimensionAddress(address) { return try dimensionReadByte(slot, host: address) }
        try touchDevice()
        let device = deviceAddress(address)
        if let value = board.readDMAByte(at: device) { return value }
        if board.contains(device) { return try board.readByte(at: device) }
        if absent(device) { throw NeXTBusError(address: address, write: false) }
        if (0x0202_0000..<0x0202_0004).contains(address) {
            return UInt8(truncatingIfNeeded: nbicControl >> ((3 - (address & 3)) * 8))
        }
        if (0x0202_0004..<0x0203_0000).contains(address) { throw NeXTBusError(address: address, write: false) }
        if let slot = nextBusRegister(at: address) {
            switch slot {
            case 8?: return 0 // interrupt status
            case 12?: return nbicInterruptMask
            case let index? where index >= 16 && index & 3 == 0:
                return UInt8(truncatingIfNeeded: nbicID >> ((3 - UInt32(index - 16) / 4) * 8))
            case _?: return 0
            case nil: throw NeXTBusError(address: address, write: false)
            }
        }
        if undecodedDeviceWindow(address) { return 0 }
        throw MachineError.unmapped(address, write: false)
    }

    /// Offset into the ROM of an access of `size` bytes lying wholly in either ROM window.
    @inline(__always) private func romOffset(_ address: UInt32, size: UInt32) -> Int? {
        if address <= 0x0002_0000 - size { return Int(address) }
        let high = address &- 0x0100_0000
        return high <= 0x0002_0000 - size ? Int(high) : nil
    }

    // Words and longs that lie wholly in RAM, ROM or video memory, which most do, are read
    // and written in one step; the others go byte by byte through the full decoding.
    mutating func readWord(at address: UInt32) throws -> UInt16 {
        let offset = Int(address &- Self.ramBase)
        if offset < ram.count - 1 { return UInt16(ram[offset]) << 8 | UInt16(ram[offset + 1]) }
        if let at = romOffset(address, size: 2) { return UInt16(rom[at]) << 8 | UInt16(rom[at + 1]) }
        if videoRange.contains(address) {
            let offset = Int(address & videoMask)
            if offset < video.count - 1 { return UInt16(video[offset]) << 8 | UInt16(video[offset + 1]) }
        }
        if let slot = dimensionAddress(address), !dimensionRegister(slot) {
            guard let value = dimension?.board.readWord(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return value
        }
        return try UInt16(readByte(at: address)) << 8 | UInt16(readByte(at: address &+ 1))
    }

    mutating func readLong(at address: UInt32) throws -> UInt32 {
        let offset = Int(address &- Self.ramBase)
        if offset < ram.count - 3 {
            return UInt32(ram[offset]) << 24 | UInt32(ram[offset + 1]) << 16
                | UInt32(ram[offset + 2]) << 8 | UInt32(ram[offset + 3])
        }
        if let at = romOffset(address, size: 4) {
            return UInt32(rom[at]) << 24 | UInt32(rom[at + 1]) << 16 | UInt32(rom[at + 2]) << 8 | UInt32(rom[at + 3])
        }
        if videoRange.contains(address) {
            let offset = Int(address & videoMask)
            if offset < video.count - 3 {
                return UInt32(video[offset]) << 24 | UInt32(video[offset + 1]) << 16
                    | UInt32(video[offset + 2]) << 8 | UInt32(video[offset + 3])
            }
        }
        if let slot = dimensionAddress(address), !dimensionRegister(slot) {
            guard let value = dimension?.board.readLong(at: slot) else { throw NeXTBusError(address: address, write: false) }
            return value
        }
        // DMA controller registers support only aligned long accesses.
        if let value = board.readDMALong(at: deviceAddress(address)) {
            try touchDevice()
            return value
        }
        return try UInt32(readWord(at: address)) << 16 | UInt32(readWord(at: address &+ 2))
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        if address < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(address) {
            throw MachineError.readOnly(address)
        }
        if (Self.ramBase..<ramEnd).contains(address) {
            ram[Int(address - Self.ramBase)] = value
            memoryWrites &+= 1
            return
        }
        if videoRange.contains(address) {
            let offset = Int(address & videoMask)
            if video[offset] != value { video[offset] = value; videoWrites &+= 1 }
            memoryWrites &+= 1
            return
        }
        if hasWriteFunctions, let alias = writeFunction(at: address) {
            let old = try readByte(at: alias.target)
            try writeByte(combinedByte(old: old, new: value, function: alias.function), at: alias.target)
            return
        }
        if let slot = dimensionAddress(address) {
            try dimensionWriteByte(value, slot, host: address)
            memoryWrites &+= 1
            return
        }
        try touchDevice()
        let device = deviceAddress(address)
        if try board.writeDMAByte(value, at: device) { return }
        if board.contains(device) { try board.writeByte(value, at: device); return }
        if absent(device) { throw NeXTBusError(address: address, write: true) }
        if (0x0202_0000..<0x0202_0008).contains(address) {
            let shift = (3 - (address & 3)) * 8
            let merged = { (old: UInt32) in old & ~(0xFF << shift) | UInt32(value) << shift }
            if address < 0x0202_0004 { nbicControl = merged(nbicControl) } else { nbicID = merged(nbicID) }
            return
        }
        if (0x0202_0008..<0x0203_0000).contains(address) { throw NeXTBusError(address: address, write: true) }
        if let slot = nextBusRegister(at: address) {
            switch slot {
            case 12?: nbicInterruptMask = value
            case 13?, 14?, 15?: break
            default: throw NeXTBusError(address: address, write: true)
            }
            return
        }
        if undecodedDeviceWindow(address) { return }
        throw MachineError.unmapped(address, write: true)
    }

    mutating func writeWord(_ value: UInt16, at address: UInt32) throws {
        let offset = Int(address &- Self.ramBase)
        if offset < ram.count - 1 {
            ram[offset] = UInt8(truncatingIfNeeded: value >> 8)
            ram[offset + 1] = UInt8(truncatingIfNeeded: value)
            memoryWrites &+= 1
            return
        }
        if videoRange.contains(address) {
            let offset = Int(address & videoMask)
            if offset < video.count - 1 {
                let high = UInt8(truncatingIfNeeded: value >> 8), low = UInt8(truncatingIfNeeded: value)
                if video[offset] != high || video[offset + 1] != low {
                    video[offset] = high
                    video[offset + 1] = low
                    videoWrites &+= 1
                }
                memoryWrites &+= 1
                return
            }
        }
        if let slot = dimensionAddress(address), !dimensionRegister(slot) {
            if dimensionIdle { needsAttention = true; dimensionIdle = false }
            guard dimension?.board.writeWord(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            memoryWrites &+= 1
            return
        }
        try writeByte(UInt8(truncatingIfNeeded: value >> 8), at: address)
        try writeByte(UInt8(truncatingIfNeeded: value), at: address &+ 1)
    }

    mutating func writeLong(_ value: UInt32, at address: UInt32) throws {
        let offset = Int(address &- Self.ramBase)
        if offset < ram.count - 3 {
            ram[offset] = UInt8(truncatingIfNeeded: value >> 24)
            ram[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
            ram[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
            ram[offset + 3] = UInt8(truncatingIfNeeded: value)
            memoryWrites &+= 1
            return
        }
        if videoRange.contains(address) {
            let offset = Int(address & videoMask)
            if offset < video.count - 3 {
                let b0 = UInt8(truncatingIfNeeded: value >> 24), b1 = UInt8(truncatingIfNeeded: value >> 16)
                let b2 = UInt8(truncatingIfNeeded: value >> 8), b3 = UInt8(truncatingIfNeeded: value)
                if video[offset] != b0 || video[offset + 1] != b1 || video[offset + 2] != b2 || video[offset + 3] != b3 {
                    video[offset] = b0
                    video[offset + 1] = b1
                    video[offset + 2] = b2
                    video[offset + 3] = b3
                    videoWrites &+= 1
                }
                memoryWrites &+= 1
                return
            }
        }
        if let slot = dimensionAddress(address), !dimensionRegister(slot) {
            if dimensionIdle { needsAttention = true; dimensionIdle = false }
            guard dimension?.board.writeLong(value, at: slot) != nil else { throw NeXTBusError(address: address, write: true) }
            memoryWrites &+= 1
            return
        }
        let device = deviceAddress(address)
        // The registers written as one long are all in the device banks.
        if (0x0200_0000..<0x0230_0000).contains(device) { try touchDevice() }
        if try board.writeDMALong(value, at: device) { return }
        if try board.writeADBLong(value, at: device) { return }
        if (0x0200_E000..<0x0200_F000).contains(device), device & 0xF == 4 {
            try board.writeKMSData(value) // One command per long write.
            return
        }
        if (0x0200_F000..<0x0201_0000).contains(device), device & 0xF == 4 {
            try board.writePrinterData(value)
            return
        }
        try writeWord(UInt16(truncatingIfNeeded: value >> 16), at: address)
        try writeWord(UInt16(truncatingIfNeeded: value), at: address &+ 2)
    }

    /// Pixels in one row of video memory.
    var rowPixels: Int { screen == .standard && !turbo ? Self.colorVideoStride : screen.width }

    /// The RGBA picture of this machine's video memory.
    func rgbaFrame() -> [UInt8] { Self.rgba(video: video, color: color, turbo: turbo, screen: screen) }

    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        BusMemory.rgba(video: video, color: color, turbo: turbo, screen: screen)
    }
}
