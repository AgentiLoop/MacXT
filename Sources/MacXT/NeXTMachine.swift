import Foundation
import M68K

enum CPUModel: String, CaseIterable, Identifiable {
    case m68000 = "68000", m68020 = "68020", m68030 = "68030", m68040 = "68040"
    var id: String { rawValue }
}

/// Virtual CPU and memory throughput relative to the existing instruction-time model,
/// not a claim about physical bus cycles. Peripheral clocks keep their original rate.
enum MachineSpeed: Int, CaseIterable, Sendable {
    case normal = 1, double = 2, quadruple = 4

    var deviceClocksPerInstruction: Int { NeXTBus.clocksPerInstruction / rawValue }
    var nanosecondsPerInstruction: Int { deviceClocksPerInstruction * 1000 / NeXTBus.clocksPerMicrosecond }
}

/// The board a 68040 runs on; the other CPUs always use the cube's monochrome board.
/// Reference: Previous NEXT_CUBE040 and NEXT_STATION with bColor, each with and without
/// bTurbo. The turbo boards need a turbo ROM (Rev 3.x). There is no color cube: a cube
/// gets color from a NeXTdimension board in a NextBus slot (`NeXTBus.dimension`).
enum MachineType: String, CaseIterable, Identifiable {
    case cube = "NeXTcube", colorStation = "NeXTstation Color"
    case cubeTurbo = "NeXTcube Turbo", colorStationTurbo = "NeXTstation Turbo Color"
    var id: String { rawValue }
    var isColor: Bool { self == .colorStation || self == .colorStationTurbo }
    var isTurbo: Bool { self == .cubeTurbo || self == .colorStationTurbo }

    init(color: Bool, turbo: Bool) {
        self = color ? (turbo ? .colorStationTurbo : .colorStation) : (turbo ? .cubeTurbo : .cube)
    }
}

/// A guest bus error (/BERR or /TEA); the CPU library takes the bus-error exception.
struct NeXTBusError: M68KAccessFault, Equatable {
    let address: UInt32
    let write: Bool
    var faultAddress: UInt32 { address }
    var faultIsWrite: Bool { write }
}

enum MachineError: Error, CustomStringConvertible {
    case invalidROM(Int)
    case needs68040
    case screenUnsupported
    case needsCube
    case dimensionScreenUnsupported
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    var description: String {
        switch self {
        case .invalidROM(let size): return "Expected a 64 or 128 KiB ROM; received \(size) bytes."
        case .needs68040: return "Color and turbo machines need the 68040."
        case .screenUnsupported: return "Another screen size needs a 68040 and a ROM that describes the screen as Rev 2.5 v66 and Rev 3.3 v74 do."
        case .needsCube: return "A NeXTdimension board needs a NeXTcube with a 68040."
        case .dimensionScreenUnsupported:
            return "The NeXTdimension board's software is not NeXTSTEP 3.3's: another screen size cannot be given to it."
        case .unmapped(let address, let write):
            return String(format: "Unimplemented %@ at $%08X", write ? "write" : "read", address)
        case .readOnly(let address): return String(format: "ROM write at $%08X", address)
        }
    }
}

/// Physical memory. The non-turbo monochrome boards have four 16 MiB RAM banks, 256 KiB
/// of two-bit video memory at $0B000000 and the memory-write-function aliases. The color
/// station has four 8 MiB banks and 2 MiB of 16-bit video memory at $2C000000, repeating
/// through $2CFFFFFF, with no aliases, NBIC or NextBus: every other address outside its
/// device bank is a bus error. Turbo boards have four 32 MiB banks and their video memory
/// repeating from $0C000000 through $0CFFFFFF, no aliases and no NBIC
/// (Previous src/cpu/memory.c 104–148, 977–988, 1017–1203).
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
    // Previous src/cpu/memory.c 1161–1172: every machine except the 68030 NeXT
    // Computer maps the 128 KiB device bank again at $02100000 (BMAP boards).
    private let mirrorsDeviceSpace: Bool
    // NBIC at $02020000–$0202FFFF, Previous src/nbic.c 29–36 and 146–244 (itomato
    // HEAD 3c34677), mapped on every non-Station machine (src/cpu/memory.c 1189–1193).
    // Zero after reset is an emulator default; nbic.c defines no reset value.
    private var nbicControl: UInt32 = 0
    private var nbicID: UInt32 = 0
    // CPU-board slot registers (src/nbic.c 255–280). The interrupt status always reads
    // clear.
    private var nbicInterruptMask: UInt8 = 0
    /// The NeXTdimension board in slot 2, if one is installed: slot space $F2000000 and
    /// board space $20000000 (Previous src/NextBus.cpp, dimension.cpp 67–135).
    var dimension: Dimension?
    /// True while the board's i860 idles: it then stays so until its interrupt pin
    /// changes or the host writes to the board, which is why such a write ends the
    /// host's batch of instructions (`needsAttention`). Kept by `NeXTMachine`.
    var dimensionIdle = false

    var interruptLevel: Int { board.interruptLevel }

    // The two questions the machine asks before every batch of instructions, as
    // mutating methods: asked of a class's stored structure, a mutating method works
    // on it in place, where a getter that is not inlined is handed a copy of all of it.
    mutating func pendingInterruptLevel() -> Int { board.interruptLevel }
    mutating func quietInstructionCount() -> Int { quietInstructions }

    /// Brings the slots' interrupt request to the host up to date with the board.
    mutating func syncSlotInterrupt() {
        // Not `if let`: that would copy the whole board with its processor.
        if dimension != nil { board.remoteInterrupt = dimension!.board.hostInterrupt }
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
        guard dimensionRegister(address) else { return dimension!.board.readByte(at: address) }
        guard let value = dimension!.board.nbicRead(address) else { throw NeXTBusError(address: host, write: false) }
        return value
    }

    private mutating func dimensionWriteByte(_ value: UInt8, _ address: UInt32, host: UInt32) throws {
        if dimensionIdle { needsAttention = true }
        guard dimensionRegister(address) else { return dimension!.board.writeByte(value, at: address) }
        guard dimension!.board.nbicWrite(value, address) else { throw NeXTBusError(address: host, write: true) }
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
        // Super Charger increases the bounded SCSI DMA budget, not device clocks.
        for _ in 0..<speed.rawValue {
            try board.scsiIO(ram: &ram)
            if board.scsiQuiet { break }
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
            dimension!.instructionsPerMicrosecond *= speed.rawValue
            // The host's driver for the board is read from a disk.
            if dimensionScreen != .standard { for id in scsiTargets.keys { scsiTargets[id]!.dimensionScreen = dimensionScreen } }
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

    /// The device-bank address a mirrored access reaches; other addresses are unchanged.
    private func deviceAddress(_ address: UInt32) -> UInt32 {
        mirrorsDeviceSpace && (0x0210_0000..<0x0212_0000).contains(address) ? address - 0x0010_0000 : address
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

    /// NextBus slot ($Fsxxxxxx) and board ($s0000000, s = 2–7) spaces, Previous
    /// src/cpu/memory.c 184–191 / 1194–1201: nil when `address` is outside them.
    private func nextBusRegister(at address: UInt32) -> Int?? {
        guard address >= 0xF000_0000 || (0x2000_0000..<0x8000_0000).contains(address) else { return nil }
        guard address >> 24 == 0xF0, address & 0x00FF_FFFF >= 0x00FF_FFE8 else { return .some(nil) }
        return .some(Int(address & 0x1F))
    }

    // Previous src/cpu/memory.c: non-turbo monochrome MWF apertures. Decode only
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

    // Independent arithmetic form of Previous's 4x4 pixel truth tables.
    // Each two-bit lane is combined separately; no carry crosses pixel boundaries.
    private func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        var result: UInt8 = 0
        for shift in stride(from: 0, to: 8, by: 2) {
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

    /// True where this machine maps nothing, which is a bus error: a station has only its
    /// device bank outside memory, a turbo cube that and NextBus (Previous
    /// src/cpu/memory.c 977–988, 1189–1203).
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
            return dimension!.board.readWord(at: slot)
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
            let value = dimension!.board.readLong(at: slot)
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
            if dimensionIdle { needsAttention = true }
            dimension!.board.writeWord(value, at: slot)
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
            if dimensionIdle { needsAttention = true }
            dimension!.board.writeLong(value, at: slot)
            memoryWrites &+= 1
            return
        }
        let device = deviceAddress(address)
        // The registers written as one long are all in the device banks.
        if (0x0200_0000..<0x0230_0000).contains(device) { try touchDevice() }
        if try board.writeDMALong(value, at: device) { return }
        if try board.writeADBLong(value, at: device) { return }
        if (0x0200_E000..<0x0200_F000).contains(device), device & 0xF == 4 {
            try board.writeKMSData(value) // One command per long write (Previous ioMem.c IoMem_lput).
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
    /// A row holds 1152 pixels, or just the 1120 shown on a turbo board
    /// (Previous src/screen.c 68–73, 78–115), or the width of another screen size.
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

/// The CPU library owns instruction semantics; all NeXT-specific state stays here.
enum Processor {
    case m68000(MC68000), m68020(MC68020), m68030(MC68030), m68040(MC68040)

    init(_ model: CPUModel) {
        switch model {
        case .m68000: self = .m68000(MC68000())
        case .m68020: self = .m68020(MC68020())
        // The NeXT Computer's board has an MC68882 beside its MC68030; the ROM tests it.
        case .m68030: self = .m68030(MC68030(coprocessor: .mc68882))
        case .m68040: self = .m68040(MC68040())
        }
    }

    var programCounter: UInt32 {
        switch self {
        case .m68000(let cpu): cpu.programCounter
        case .m68020(let cpu): cpu.programCounter
        case .m68030(let cpu): cpu.programCounter
        case .m68040(let cpu): cpu.programCounter
        }
    }

    var registerSnapshot: (data: [UInt32], address: [UInt32], status: UInt16) {
        switch self {
        case .m68000(let cpu): ((0..<8).map { cpu[data: $0] }, (0..<8).map { cpu[address: $0] }, cpu.statusRegister)
        case .m68020(let cpu): ((0..<8).map { cpu[data: $0] }, (0..<8).map { cpu[address: $0] }, cpu.statusRegister)
        case .m68030(let cpu): ((0..<8).map { cpu[data: $0] }, (0..<8).map { cpu[address: $0] }, cpu.statusRegister)
        case .m68040(let cpu): ((0..<8).map { cpu[data: $0] }, (0..<8).map { cpu[address: $0] }, cpu.statusRegister)
        }
    }

    var isStopped: Bool {
        switch self {
        case .m68000(let cpu): cpu.isStopped
        case .m68020(let cpu): cpu.isStopped
        case .m68030(let cpu): cpu.isStopped
        case .m68040(let cpu): cpu.isStopped
        }
    }

    mutating func reset(memory: inout NeXTBus) throws {
        switch self {
        case .m68000(var cpu): defer { self = .m68000(cpu) }; try cpu.reset(memory: &memory)
        case .m68020(var cpu): defer { self = .m68020(cpu) }; try cpu.reset(memory: &memory)
        case .m68030(var cpu): defer { self = .m68030(cpu) }; try cpu.reset(memory: &memory)
        case .m68040(var cpu): defer { self = .m68040(cpu) }; try cpu.reset(memory: &memory)
        }
    }

    mutating func step(memory: inout NeXTBus) throws {
        switch self {
        case .m68000(var cpu): defer { self = .m68000(cpu) }; _ = try cpu.step(memory: &memory)
        case .m68020(var cpu): defer { self = .m68020(cpu) }; try cpu.step(memory: &memory)
        case .m68030(var cpu): defer { self = .m68030(cpu) }; try cpu.step(memory: &memory)
        case .m68040(var cpu): defer { self = .m68040(cpu) }; try cpu.step(memory: &memory)
        }
    }

    /// Runs up to `count` instructions in one go, as `MC68040.run` describes; `executed`
    /// receives how many. The 68000 has no such call and runs one.
    mutating func run(memory: inout NeXTBus, instructions count: Int, executed: inout Int) throws {
        switch self {
        case .m68000(var cpu):
            defer { self = .m68000(cpu) }
            executed = 0
            _ = try cpu.step(memory: &memory)
            executed = 1
        case .m68020(var cpu): defer { self = .m68020(cpu) }; try cpu.run(memory: &memory, instructions: count, executed: &executed)
        case .m68030(var cpu): defer { self = .m68030(cpu) }; try cpu.run(memory: &memory, instructions: count, executed: &executed)
        case .m68040(var cpu): defer { self = .m68040(cpu) }; try cpu.run(memory: &memory, instructions: count, executed: &executed)
        }
    }

    mutating func interrupt(level: Int, memory: inout NeXTBus) throws {
        switch self {
        case .m68000(var cpu): defer { self = .m68000(cpu) }; _ = try cpu.interrupt(level: level, memory: &memory)
        case .m68020(var cpu): defer { self = .m68020(cpu) }; _ = try cpu.interrupt(level: level, memory: &memory)
        case .m68030(var cpu): defer { self = .m68030(cpu) }; _ = try cpu.interrupt(level: level, memory: &memory)
        case .m68040(var cpu): defer { self = .m68040(cpu) }; _ = try cpu.interrupt(level: level, memory: &memory)
        }
    }
}

final class NeXTMachine {
    let model: CPUModel
    var bus: NeXTBus
    private(set) var cpu: Processor
    private(set) var instructions = 0
    private var previousInterruptLevel = 0

    // Host input waiting for the guest. The keyboard/mouse interface holds one record at
    // a time, so key and button changes queue up and pointer movement accumulates; `run`
    // hands over the next one as soon as the guest has read the last.
    private enum Input {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case buttons(left: Bool, right: Bool)
    }
    private var inputQueue: [Input] = []
    private var motion = (dx: 0, dy: 0)
    // Movement goes out as one record per 16 ms of guest time, like a polled mouse.
    private var motionDue = 0
    private var buttons = (left: false, right: false)
    private var deliveredButtons = (left: false, right: false)

    /// Queues a key press or release; `keycode` and `modifiers` are as for `NeXTBus.key`.
    func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) {
        inputQueue.append(.key(keycode, modifiers: modifiers, down: down))
    }

    /// Adds pointer movement in guest pixels, right and down positive.
    func mouseMove(dx: Int, dy: Int) {
        motion.dx += dx
        motion.dy += dy
    }

    /// Queues a press or release of the left or right mouse button.
    func mouseButton(left: Bool, down: Bool) {
        if left { buttons.left = down } else { buttons.right = down }
        inputQueue.append(.buttons(left: buttons.left, right: buttons.right))
    }

    /// NeXTSTEP 3.3 multiplies each mouse record by a factor chosen from its size (the
    /// larger axis plus half the smaller): measured here with its default settings as
    /// 1 up to size 2, then 2, 4, 6, 8 for sizes 3 to 6 and 10 from 7 up. To move the
    /// guest's pointer by the pixels the host asked for, this picks the largest record
    /// whose multiplied movement does not overshoot, and what factor the guest applies.
    static func mouseStep(toward x: Int, _ y: Int) -> (dx: Int, dy: Int, factor: Int) {
        func size(_ dx: Int, _ dy: Int) -> Int { max(dx, dy) + min(dx, dy) / 2 }
        var best = (dx: 0, dy: 0, factor: 1)
        // Sizes of 7 and more are multiplied by 10.
        let far = (dx: min(63, abs(x) / 10), dy: min(63, abs(y) / 10))
        if size(far.dx, far.dy) >= 7 { best = (far.dx, far.dy, 10) }
        // Below that each size has its own factor; take the record that covers the most.
        for (limit, factor) in [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)] {
            for dx in 0...min(limit, abs(x) / factor) {
                for dy in 0...min(limit, abs(y) / factor) where size(dx, dy) == limit
                    && (dx + dy) * factor > (best.dx + best.dy) * best.factor {
                    best = (dx, dy, factor)
                }
            }
        }
        return (best.dx * x.signum(), best.dy * y.signum(), best.factor)
    }

    private func deliverInput() throws {
        guard !bus.keyboardMouseRecordPending else { return }
        if !inputQueue.isEmpty {
            switch inputQueue.removeFirst() {
            case .key(let keycode, let modifiers, let down):
                try bus.key(keycode, modifiers: modifiers, down: down)
            case .buttons(let left, let right):
                deliveredButtons = (left, right)
                bus.mouse(dx: 0, dy: 0, left: left, right: right)
            }
        } else {
            guard instructions >= motionDue else { return }
            motionDue = instructions + bus.instructions(forMicroseconds: 16_000)
            let (dx, dy, factor) = Self.mouseStep(toward: motion.dx, motion.dy)
            motion.dx -= dx * factor
            motion.dy -= dy * factor
            bus.mouse(dx: dx, dy: dy, left: deliveredButtons.left, right: deliveredButtons.right)
        }
    }

    /// A drive whose medium can be changed while the machine runs.
    enum Drive: Sendable, Hashable, CaseIterable { case cdROM, floppy }

    // The SCSI ID of the CD-ROM drive, if the machine has one.
    private let cdROMID: Int?

    /// Whether `drive` holds a medium; nil when the machine has no such drive.
    func hasMedia(in drive: Drive) -> Bool? {
        switch drive {
        case .cdROM: cdROMID.flatMap { bus[scsiTarget: $0]?.hasMedia }
        case .floppy: bus.floppyHasMedia
        }
    }

    /// Puts `media` in `drive` in place of what is there, or with nil takes that out.
    func insert(_ media: Media?, in drive: Drive) throws {
        switch drive {
        case .cdROM:
            guard let cdROMID, var target = bus[scsiTarget: cdROMID] else { return }
            if let media { try target.insert(media) } else { target.eject() }
            bus[scsiTarget: cdROMID] = target
        case .floppy: try bus.insertFloppy(media)
        }
    }

    init(rom: Data, model: CPUModel, machine: MachineType = .cube, turbo: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, speed: MachineSpeed = .normal) throws {
        self.model = model
        cdROMID = scsiTargets.keys.sorted().first { scsiTargets[$0]!.isRemovable }
        bus = try NeXTBus(rom: rom, model: model, machine: machine, turbo: turbo, screen: screen,
                          scsiTargets: scsiTargets, dimensionROM: dimensionROM, dimensionScreen: dimensionScreen,
                          floppyDrive: floppyDrive, speed: speed)
        hasDimension = bus.dimension != nil
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    func reset() throws {
        cpu = Processor(model)
        instructions = 0
        kernelCheckDue = 0
        kernelChecksEnd = 0
        previousInterruptLevel = 0
        inputQueue.removeAll()
        motion = (0, 0)
        motionDue = 0
        dimensionSynced = 0
        dimensionNanosecondRemainder = 0
        skippedSinceSync = 0
        bus.dimension?.reset()
        bus.dimensionIdle = false
        bus.resetDevices()
        isShuttingDown = false
        systemCallHandler = nil
        handlerLookupDue = 0
        try cpu.reset(memory: &bus)
    }

    /// True from when the guest's system starts to shut down until the machine is off or
    /// its ROM runs again, to restart it or as the ROM monitor. The guest shows nothing of
    /// it: measured with NeXTSTEP 3.3 on a NeXTstation Turbo Color, Power Off in the
    /// Workspace left an empty screen for 115 million instructions, 18 seconds, before
    /// the clock chip was told to cut the power. A system that restarts shuts down too.
    private(set) var isShuttingDown = false

    /// Looks whether a 68040 has just trapped for one of the two system calls a shutdown
    /// is made of. A system call of NeXT's kernel is TRAP #4 with its number in D0 and
    /// its arguments on the user stack, and a trap from user mode ends the batch of
    /// instructions it is in, so the processor then stands at the trap's handler.
    /// - 37, kill, of process 1 with SIGTSTP (18): what shuts the system down stops init
    ///   first. In that measurement it came 9 million instructions, 1.5 seconds, after
    ///   the click, and logging out made no such call.
    /// - 55, reboot: the kernel is asked to halt or restart, there 45 million
    ///   instructions, 7 seconds, before the power went.
    private func watchShutdown() {
        if instructions >= handlerLookupDue {
            handlerLookupDue = instructions + Self.handlerLookupInterval
            if case .m68040(let cpu) = cpu { systemCallHandler = ramLong(at: cpu.vectorBaseRegister &+ 36 * 4) }
        }
        // Nearly every batch ends here, at the cost of one comparison.
        let pc = cpu.programCounter
        if isShuttingDown {
            guard pc < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(pc) else { return }
        } else if pc != systemCallHandler {
            return
        }
        guard case .m68040(let cpu) = cpu, cpu.statusRegister & 0x2000 != 0 else { return }
        if isShuttingDown {
            isShuttingDown = false
            return
        }
        switch cpu[data: 0] {
        case 55: isShuttingDown = true
        case 37:
            // The arguments follow the return address. NeXTSTEP 3.3's kill has a saved
            // register on the stack before that.
            let stack = (1...3).map { userLong(at: cpu.userStackPointer &+ UInt32($0 * 4), of: cpu) }
            isShuttingDown = stack[0] == 1 && stack[1] == 18 || stack[1] == 1 && stack[2] == 18
        default: break
        }
    }

    // Where TRAP #4 leads, in RAM, where a kernel has its vectors. A kernel sets them once
    // as it starts, so the handler is looked up only every so many instructions.
    private var systemCallHandler: UInt32?
    private var handlerLookupDue = 0
    private static let handlerLookupInterval = 4096

    /// The long at a physical address, if it lies in RAM.
    private func ramLong(at address: UInt32) -> UInt32? {
        let offset = Int(address &- NeXTBus.ramBase)
        guard offset < bus.ram.count - 3 else { return nil }
        return UInt32(bus.ram[offset]) << 24 | UInt32(bus.ram[offset + 1]) << 16
            | UInt32(bus.ram[offset + 2]) << 8 | UInt32(bus.ram[offset + 3])
    }

    /// The long at an address of the user address space, if a page of RAM is mapped
    /// there: the 68040's three levels of tables from the user root pointer, with pages
    /// of 8 KiB or 4 KiB, or the address itself while translation is off.
    private func userLong(at address: UInt32, of cpu: MC68040) -> UInt32? {
        let control = cpu.translationControlRegister
        guard control & 0x8000 != 0 else { return ramLong(at: address) }
        let large = control & 0x4000 != 0
        guard let root = ramLong(at: (cpu.userRootPointer & 0xFFFF_FE00) + (address >> 25) * 4), root & 2 != 0,
              let pointer = ramLong(at: (root & 0xFFFF_FE00) + (address >> 18 & 0x7F) * 4), pointer & 2 != 0,
              var page = ramLong(at: (pointer & (large ? 0xFFFF_FF80 : 0xFFFF_FF00))
                                 + (large ? address >> 13 & 0x1F : address >> 12 & 0x3F) * 4)
        else { return nil }
        if page & 3 == 2 { page = ramLong(at: page & ~3) ?? 0 } // an indirect descriptor
        guard page & 1 != 0 else { return nil }
        let offset: UInt32 = large ? 0x1FFF : 0x0FFF
        return ramLong(at: page & ~offset | address & offset)
    }

    // A NeXTdimension board runs its i860 for the time each batch of 68k instructions
    // took, so the batches are kept short: this many instructions, 82 µs of machine time.
    private let hasDimension: Bool
    private var dimensionNanosecondRemainder = 0
    private var dimensionSynced = 0
    private static let dimensionBatch = 512
    // Instructions of an idle loop passed over since the board last caught up.
    private var skippedSinceSync = 0

    /// Lets the board catch up with the instructions run since the last call, and its
    /// interrupt request reach the host.
    private func syncDimension() throws {
        let elapsed = instructions - dimensionSynced
        if elapsed > 0 {
            let numerator = elapsed * bus.speed.deviceClocksPerInstruction * 1000 + dimensionNanosecondRemainder
            let nanoseconds = numerator / bus.baseCPUFrequencyMHz
            dimensionNanosecondRemainder = numerator % bus.baseCPUFrequencyMHz
            let worked = bus.dimension!.advance(nanoseconds: nanoseconds)
            if bus.dimension!.kernelRefusesScreen { throw MachineError.dimensionScreenUnsupported }
            dimensionSynced = instructions
            // The host waited and the board had nothing to do either: the machine rested.
            if worked == 0 { restInstructions += skippedSinceSync }
            skippedSinceSync = 0
            bus.dimensionIdle = bus.dimension!.idle
        }
        bus.syncSlotInterrupt()
    }

    /// How many instructions the host may run before the board has to catch up: few
    /// while its i860 works, so that the two keep step; while it idles, up to its next
    /// retrace signal, as nothing else can wake it but a write that ends the batch.
    private func dimensionBatchLimit() -> Int {
        let batch = Self.dimensionBatch * bus.speed.rawValue
        guard bus.dimensionIdle else { return batch }
        return max(batch, bus.dimension!.nanosecondsToRetrace * bus.baseCPUFrequencyMHz / (bus.speed.deviceClocksPerInstruction * 1000))
    }

    /// Instructions counted in `instructions` that were passed over instead of executed,
    /// while the guest sat in an idle loop.
    private(set) var idleInstructions = 0
    /// Those of `idleInstructions` during which nothing else in the machine worked
    /// either: time a host that runs the machine as fast as it can may sleep through.
    /// A NeXTdimension board's i860 often works while the host's processor waits for it.
    private(set) var restInstructions = 0
    // A device access ended the last batch: the next instruction runs on its own.
    private var singleNext = false
    // Instructions run since the last memory write, device access or mode change, and how
    // many of them it takes before the machine looks for an idle loop.
    // While the screen is not the boards' own: when to look next for a kernel being loaded,
    // and until when. A kernel is loaded after the ROM has run. The ROM runs in supervisor
    // mode: the guest's own programs run at the same low addresses, in user mode, and are
    // no sign of a kernel to come.
    private var kernelCheckDue = 0
    private var kernelChecksEnd = 0
    private static let kernelCheckInterval = 1_000_000, kernelLoadTime = 500_000_000

    private var cleanRun = 0
    private var cleanNeeded = NeXTMachine.cleanMinimum
    private static let cleanMinimum = 256, cleanMaximum = 65_536
    private static let longestIdleLoop = 64

    /// Runs `limit` instructions, or fewer if the CPU stops. The result is the same as
    /// executing them one at a time with a device tick after each: the CPU runs in
    /// batches that end at the next device event, and an instruction that touches a device
    /// runs on its own, when device time is exact.
    ///
    /// With `skippingIdle`, a loop that only reads memory and returns to the very same
    /// processor state, like the kernel's wait for something to do, is not executed over
    /// and over: nothing but an interrupt can end it, so device time passes to the next
    /// event at once and the instructions are counted as run.
    func run(instructions limit: Int, skippingIdle: Bool = false) throws {
        var remaining = max(0, limit)
        while remaining > 0 {
            if instructions >= kernelCheckDue && bus.screen != .standard {
                kernelCheckDue = instructions + Self.kernelCheckInterval
                let pc = cpu.programCounter
                if (pc < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(pc)) && cpu.registerSnapshot.status & 0x2000 != 0 {
                    kernelChecksEnd = instructions + Self.kernelLoadTime
                }
                if instructions < kernelChecksEnd { bus.extendKernelVideoMemory() }
            }
            let writes = bus.memoryWrites
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            if hasDimension { try syncDimension() }
            let level = bus.pendingInterruptLevel()
            // The library accepts a level-7 request regardless of SR's mask. Present
            // it only on a transition to 7, not repeatedly while the line stays high.
            if level != 0 && (level != 7 || previousInterruptLevel != 7) {
                try cpu.interrupt(level: level, memory: &bus)
            }
            previousInterruptLevel = level
            if cpu.isStopped { break }

            // Up to and including the tick that runs the next device event.
            var batch = min(remaining, bus.quietInstructionCount() + 1)
            if hasDimension { batch = min(batch, dimensionBatchLimit()) }
            // Pointer movement goes out at a set instruction count.
            if motion.dx != 0 || motion.dy != 0 { batch = min(batch, max(1, motionDue - instructions)) }
            if skippingIdle && cleanRun < cleanNeeded { batch = min(batch, cleanNeeded - cleanRun) }

            if singleNext || batch == 1 {
                bus.needsAttention = false
                try cpu.step(memory: &bus)
                instructions += 1
                watchShutdown()
                try bus.tick()
                remaining -= 1
                singleNext = bus.needsAttention
                cleanRun = singleNext || bus.memoryWrites != writes ? 0 : cleanRun + 1
                continue
            }
            if skippingIdle && cleanRun >= cleanNeeded {
                let limit = min(batch, Self.longestIdleLoop)
                let (ran, result) = try probeIdleLoop(limit: limit)
                remaining -= ran
                switch result {
                case .periodic:
                    cleanNeeded = Self.cleanMinimum
                    let skipped = batch - ran
                    try bus.advance(instructions: skipped)
                    instructions += skipped
                    idleInstructions += skipped
                    if hasDimension { skippedSinceSync += skipped } else { restInstructions += skipped }
                    remaining -= skipped
                case .unfinished where limit < Self.longestIdleLoop:
                    break // A device event came first; look again after it.
                default:
                    cleanRun = 0
                    cleanNeeded = min(cleanNeeded * 2, Self.cleanMaximum)
                }
                continue
            }
            let done = try runBatch(batch)
            remaining -= done
            let clean = done == batch && !singleNext && !bus.needsAttention && bus.memoryWrites == writes
            cleanRun = clean ? cleanRun + done : 0
        }
        if hasDimension { try syncDimension() }
    }

    /// The reference for `run`: one instruction, one device tick and one look at the
    /// interrupt lines at a time. Tests compare the two.
    func runStepwise(instructions limit: Int) throws {
        for _ in 0..<max(0, limit) {
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            if hasDimension { try syncDimension() }
            let level = bus.interruptLevel
            if level != 0 && (level != 7 || previousInterruptLevel != 7) {
                try cpu.interrupt(level: level, memory: &bus)
            }
            previousInterruptLevel = level
            if cpu.isStopped { break }
            try cpu.step(memory: &bus)
            instructions += 1
            try bus.tick()
        }
        if hasDimension { try syncDimension() }
    }

    /// Runs up to `count` instructions as one batch and brings the devices up to date.
    /// Returns how many ran: fewer when the CPU's mode changed or the last one touched a
    /// device, and none when the first one did before device time was exact.
    private func runBatch(_ count: Int) throws -> Int {
        var done = 0
        var failure: (any Error)?
        bus.needsAttention = false
        bus.deviceTimeExact = false
        do {
            try cpu.run(memory: &bus, instructions: count, executed: &done)
        } catch is NeXTBus.DeviceTimeStale {
            singleNext = true
        } catch {
            failure = error
        }
        bus.deviceTimeExact = true
        instructions += done
        watchShutdown()
        try bus.catchUp(instructions: done)
        if let failure { throw failure }
        return done
    }

    private enum IdleProbe { case periodic, unfinished, busy }

    /// Runs instructions one at a time, `limit` at most, until the processor is back in
    /// exactly the state it starts in, having written no memory, touched no device and
    /// kept its interrupt mask: the loop it is in then repeats until an interrupt.
    private func probeIdleLoop(limit: Int) throws -> (ran: Int, result: IdleProbe) {
        guard case .m68040(let start) = cpu else { return (0, .busy) }
        let writes = bus.memoryWrites
        var ran = 0
        while ran < limit {
            let done = try runBatch(1)
            ran += done
            guard done == 1, !bus.needsAttention, bus.memoryWrites == writes,
                  case .m68040(let now) = cpu, now.statusRegister & 0x2700 == start.statusRegister & 0x2700
            else { return (ran, .busy) }
            if now == start { return (ran, .periodic) }
        }
        return (ran, .unfinished)
    }
}
