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
    /// Counts the writes to RAM and video memory, and those to video memory alone.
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

    private var clocks = 0
    private var scsiClocks = 0
    private var ethernetDue = 0
    private var opticalDue = 0
    private var microsecondDue = 0

    /// The instructions that span `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int, speed: MachineSpeed = .normal, turbo: Bool = false) -> Int {
        let clocks = speed.deviceClocksPerInstruction
        return (microseconds * (turbo ? 33 : 25) + clocks - 1) / clocks
    }

    /// Advances device time by one instruction and runs device events that fall due.
    mutating func tick() throws {
        // One 16-byte burst a tick at most, at a rate counted in device clocks — one
        // burst every four, which is one an instruction at 1x — so that the Super
        // Charger changes the processor's speed and not the disk's.
        //
        // Two bursts served inside one tick, with no instruction of the guest's between
        // them, stop NeXTSTEP 3.3's driver dead. Measured on a NeXTcube Turbo with the
        // Rev 3.3 v74 ROM: a burst every two clocks at 1x, which is two a tick, logs
        // "sd0 (0,0): scsi_timer: timeout op:0x28" on the first large read of the boot,
        // retries and never reaches the Workspace, while those very same 16.5 bursts a
        // microsecond at Super Charger 2x — one a tick, an instruction being two clocks
        // there — boot to the File Viewer in the usual 60 device seconds. The rate is
        // not what the driver minds; being served twice without running in between is.
        // A burst every clock (four a tick) happens to boot as well, so the fault is not
        // simply "more than one": it is not understood, and this keeps the machine on
        // the side of it that every measurement so far has found sound.
        //
        // The controller is left alone entirely while it has nothing in hand: this runs
        // on every instruction, and a machine not using its disk was paying for it.
        if !board.scsiQuiet {
            scsiClocks += speed.deviceClocksPerInstruction
            if scsiClocks >= Self.clocksPerInstruction {
                scsiClocks -= Self.clocksPerInstruction
                try board.scsiIO(ram: &ram)
                if board.scsiQuiet { scsiClocks = 0 }
            }
        }
        clocks += speed.deviceClocksPerInstruction
        while clocks >= microsecondDue {
            microsecondDue += baseCPUFrequencyMHz
            board.advanceMicrosecond()
            if board.soundOutputActive { board.soundMicrosecond(ram: ram) }
            if board.dspActive { board.dspMicrosecond(ram: &ram) }
            if board.sccDMAActive { board.sccMicrosecond(ram: ram) }
            if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
        }
        if clocks >= opticalDue, try board.opticalECCStep(ram: &ram) {
            opticalDue = clocks + (OpticalController.eccStepClocks * baseCPUFrequencyMHz + Self.clocksPerMicrosecond - 1) / Self.clocksPerMicrosecond
        }
        if let soon = board.ethernetPassWanted() { ethernetDue = min(ethernetDue, clocks + soon * baseCPUFrequencyMHz) }
        guard clocks >= ethernetDue else { return }
        ethernetDue = clocks + (try board.ethernetIO(ram: &ram) ?? 500) * baseCPUFrequencyMHz
    }

    /// How many of the coming `tick` calls do nothing but count time: all those before
    /// the next device event. None while the SCSI controller transfers data, which it
    /// does a burst per instruction.
    var quietInstructions: Int {
        guard board.scsiQuiet else { return 0 }
        var due = min(ethernetDue, microsecondDue + (board.quietMicroseconds - 1) * baseCPUFrequencyMHz)
        if board.opticalECCPending { due = min(due, opticalDue) }
        // The first tick to reach `due` runs the event.
        let perInstruction = speed.deviceClocksPerInstruction
        return max(1, (due - clocks + perInstruction - 1) / perInstruction) - 1
    }

    /// Advances device time by `count` instructions, exactly as that many `tick` calls.
    mutating func advance(instructions count: Int) throws {
        var left = count
        while left > 0 {
            let quiet = min(left, quietInstructions)
            if quiet > 0 {
                clocks += quiet * speed.deviceClocksPerInstruction
                if clocks >= microsecondDue {
                    let crossed = (clocks - microsecondDue) / baseCPUFrequencyMHz + 1
                    microsecondDue += crossed * baseCPUFrequencyMHz
                    board.pass(quietMicroseconds: crossed)
                }
                left -= quiet
            }
            if left > 0 {
                try tick()
                left -= 1
            }
        }
    }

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
        guard rom.count == 64 * 1024 || rom.count == 128 * 1024 else { throw MachineError.invalidROM(rom.count) }
        guard (machine == .cube && !turbo) || model == .m68040 else { throw MachineError.needs68040 }
        var scsiTargets = scsiTargets
        if let dimensionROM {
            guard !machine.isColor, model == .m68040 else { throw MachineError.needsCube }
            dimension = Dimension(rom: dimensionROM, screen: dimensionScreen)
            // Scale the board's processor and its RAM/VRAM work, not its retrace clock.
            dimension?.instructionsPerMicrosecond *= speed.rawValue
            // The host's driver for the board is read from a disk.
            if dimensionScreen != .standard { for id in scsiTargets.keys { scsiTargets[id]?.dimensionScreen = dimensionScreen } }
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

    /// The window this emulator does not decode and the guest touches anyway:
    /// $0220_0000, which the ROM reads as a probe, and $0221_0000–3, which NeXTSTEP
    /// writes once the Workspace is up. Reads give zero and writes are dropped.
    ///
    /// Every 68040 board does it, not only the turbo ones — a NeXTcube, a cube with a
    /// NeXTdimension and a turbo cube all reach $0221_0000 with the same disk — so this
    /// follows the mirror, which is what tells a 68040 from the 68030 board.
    ///
    /// This is a stopgap, and deliberately a narrow one. Folding the window down to the
    /// device bank — as the 68040 boards' BMAP mirror at $0210_0000 is folded — was
    /// tried both for the whole window and for the four bytes alone, on the theory that
    /// they are `NEXT_P_BRIGHTNESS` reached with a BMAP base of $0020_0000. Both stop
    /// the kernel at 233M instructions with a translation fault, where leaving the
    /// accesses alone boots to the Workspace. Whatever is there, it is not the
    /// brightness register, and halting the machine over it helps nobody.
    private func undecodedDeviceWindow(_ address: UInt32) -> Bool {
        mirrorsDeviceSpace && (0x0220_0000..<0x0222_0000).contains(address)
    }

    /// The device-bank address a mirrored access reaches; other addresses are unchanged.
    ///
    /// NetBSD's `next68k/include/cpu.h` writes the registers behind the BMAP chip as
    /// `NEXT_SLOT_ID_BMAP + $0200_6000` upwards — Ethernet, the DSP, the disk, SCSI, the
    /// floppy, the timer, the SCC, the event counter, the brightness at $0201_0000 and
    /// the memory timings — and gives that base as $0010_0000 on the 68040 boards. The
    /// registers that are not behind the BMAP, the DMA channels at $0200_00xx among
    /// them, keep their own addresses.
    ///
    /// Turbo boards touch $0220_0000 and $0221_0000–3, which this emulator does not
    /// decode. Folding them down to the device bank was tried twice — the whole window,
    /// and just the four bytes that look like `NEXT_P_BRIGHTNESS` with a BMAP base of
    /// $0020_0000 — and both stop the kernel at 233M instructions with a translation
    /// fault, where leaving them alone boots to the Workspace. So whatever lives there
    /// is not the brightness register, and `undecodedDeviceWindow` below swallows the
    /// accesses rather than guessing: a halt there stops a machine that otherwise runs.
    private func deviceAddress(_ address: UInt32) -> UInt32 {
        if mirrorsDeviceSpace, (0x0210_0000..<0x0212_0000).contains(address) {
            return address - 0x0010_0000
        }

        return address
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

    /// NextBus slot ($Fsxxxxxx) and board ($s0000000, s = 2–7) spaces: nil when
    /// `address` is outside them.
    private func nextBusRegister(at address: UInt32) -> Int?? {
        guard address >= 0xF000_0000 || (0x2000_0000..<0x8000_0000).contains(address) else { return nil }
        guard address >> 24 == 0xF0, address & 0x00FF_FFFF >= 0x00FF_FFE8 else { return .some(nil) }
        return .some(Int(address & 0x1F))
    }

    // Non-turbo monochrome MWF apertures. Decode only
    // the mapped VRAM span, not the holes between its four 16-MiB-spaced aliases.
    private func writeFunction(at address: UInt32) -> (target: UInt32, function: UInt32)? {
        if (0x1000_0000..<0x2000_0000).contains(address) {
            return (Self.ramBase | (address & 0x03FF_FFFF), (address >> 26) & 3)
        }
        if (0x0C00_0000..<0x1000_0000).contains(address), address & 0x00FF_FFFF < UInt32(video.count) {
            return (Self.videoBase | (address & videoMask), (address >> 24) & 3)
        }
        return nil
    }

    // Arithmetic form of the MWF 4x4 pixel truth tables.
    // Each two-bit lane is combined separately; no carry crosses pixel boundaries.
    private static let writeFunctionNibbles: [UInt8] = (0..<1024).map { index in
        let function = index >> 8
        let old = UInt8((index >> 4) & 15), new = UInt8(index & 15)
        var result: UInt8 = 0
        for shift in stride(from: 0, to: 4, by: 2) {
            let a = (old >> shift) & 3
            let b = (new >> shift) & 3
            let pixel: UInt8
            switch function {
            case 0: pixel = (a * b + 1) / 3
            case 1: pixel = min(3, a + b)
            case 2: pixel = (a * (3 - b) + 1) / 3
            default: pixel = 3 - ((3 - a) * (3 - b) + 1) / 3
            }
            result |= pixel << shift
        }
        return result
    }

    private func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        let base = Int(function) << 8
        return Self.writeFunctionNibbles[base | Int(old & 15) << 4 | Int(new & 15)]
            | Self.writeFunctionNibbles[base | Int(old >> 4) << 4 | Int(new >> 4)] << 4
    }

    /// True where this machine maps nothing, which is a bus error: a station has only its
    /// device bank outside memory, a turbo cube that and NextBus.
    private func absent(_ device: UInt32) -> Bool {
        guard color || turbo, !(0x0200_0000..<0x0202_0000).contains(device) else { return false }
        return color || nextBusRegister(at: device) == nil
    }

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

    // Words and longs that lie wholly in RAM or video memory, which most do, are read
    // and written in one step; the others go byte by byte through the full decoding.
    mutating func readWord(at address: UInt32) throws -> UInt16 {
        let offset = Int(address &- Self.ramBase)
        if offset < ram.count - 1 { return UInt16(ram[offset]) << 8 | UInt16(ram[offset + 1]) }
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
            video[Int(address & videoMask)] = value
            memoryWrites &+= 1
            videoWrites &+= 1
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
                video[offset] = UInt8(truncatingIfNeeded: value >> 8)
                video[offset + 1] = UInt8(truncatingIfNeeded: value)
                memoryWrites &+= 1
                videoWrites &+= 1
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
                video[offset] = UInt8(truncatingIfNeeded: value >> 24)
                video[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
                video[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
                video[offset + 3] = UInt8(truncatingIfNeeded: value)
                memoryWrites &+= 1
                videoWrites &+= 1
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

    /// The RGBA picture of a copy of video memory. Monochrome: four pixels per byte, most
    /// significant pixel first; zero is white. Color: one big-endian 16-bit word per
    /// pixel, four bits each of red, green and blue from the top and four unused bits.
    /// A row holds 1152 pixels, or just the 1120 shown on a turbo board, or the width of
    /// another screen size.
    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        let rowPixels = screen == .standard && !turbo ? colorVideoStride : screen.width
        let videoWidth = screen.width, videoHeight = screen.height
        var pixels = [UInt8](repeating: 255, count: videoWidth * videoHeight * 4)
        pixels.withUnsafeMutableBufferPointer { output in
            video.withUnsafeBufferPointer { source in
                for y in 0..<videoHeight where color {
                    var offset = y * videoWidth * 4
                    var word = y * rowPixels * 2
                    for _ in 0..<videoWidth {
                        output[offset] = (source[word] >> 4) * 17
                        output[offset + 1] = (source[word] & 0x0F) * 17
                        output[offset + 2] = (source[word + 1] >> 4) * 17
                        offset += 4
                        word += 2
                    }
                }
                for y in 0..<videoHeight where !color {
                    var offset = y * videoWidth * 4
                    for column in 0..<videoWidth / 4 {
                        let packed = source[y * rowPixels / 4 + column]
                        for pixel in 0..<4 {
                            let shade = 255 - ((packed >> UInt8(6 - pixel * 2)) & 3) * 85
                            output[offset] = shade
                            output[offset + 1] = shade
                            output[offset + 2] = shade
                            offset += 4
                        }
                    }
                }
            }
        }
        return pixels
    }
}
