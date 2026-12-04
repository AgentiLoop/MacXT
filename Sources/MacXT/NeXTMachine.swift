import Foundation
import M68K

enum CPUModel: String, CaseIterable, Identifiable {
    case m68000 = "68000", m68020 = "68020", m68030 = "68030", m68040 = "68040"
    var id: String { rawValue }
}

/// The board a 68040 runs on; the other CPUs always use the cube's monochrome board.
/// The NeXTcube and the NeXTstation Color, each as a non-turbo or a turbo board.
/// The turbo boards need a turbo ROM (Rev 3.x). There is no color cube: a cube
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

/// The guest screen in pixels. The boards' own is 1120 by 832. Any other size is something
/// no NeXT had, and only the turbo boards can be given one: NeXTSTEP reads their screen
/// size from the display counts of the turbo memory controller (`TMC.screen`). The ROM's
/// own description of the display is changed in the machine's copy of the ROM
/// (`NeXTBus.describingScreen`), video memory grows to hold the picture, and the kernel
/// is told of that as it is loaded (`NeXTBus.extendKernelVideoMemory`).
struct ScreenSize: Equatable, Sendable {
    let width: Int
    let height: Int
    static let standard = ScreenSize(width: 1120, height: 832)
    static let hd = ScreenSize(width: 1920, height: 1080)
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
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    var description: String {
        switch self {
        case .invalidROM(let size): return "Expected a 64 or 128 KiB ROM; received \(size) bytes."
        case .needs68040: return "Color and turbo machines need the 68040."
        case .screenUnsupported: return "Another screen size needs a Turbo machine and its Rev 3.x ROM."
        case .needsCube: return "A NeXTdimension board needs a NeXTcube with a 68040."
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
    let screen: ScreenSize
    var ram: [UInt8]
    var video: [UInt8]
    private let ramEnd: UInt32
    private let videoRange: Range<UInt32>
    private let videoMask: UInt32
    private let hasWriteFunctions: Bool
    private var board: BoardRegisters
    // Every machine except the 68030 NeXT
    // Computer maps the 128 KiB device bank again at $02100000 (BMAP boards).
    private let mirrorsDeviceSpace: Bool
    // NBIC at $02020000–$0202FFFF, mapped on every non-Station machine.
    // Zero after reset is an emulator default.
    private var nbicControl: UInt32 = 0
    private var nbicID: UInt32 = 0
    // CPU-board slot registers. The interrupt status always reads clear.
    private var nbicInterruptMask: UInt8 = 0
    /// The NeXTdimension board in slot 2, if one is installed: slot space $F2000000 and
    /// board space $20000000.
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

    // Device time is counted in CPU clocks. The 25 MHz NeXT CPUs are untimed in M68K, so
    // every instruction counts as 4 clocks. The figure comes from the Rev 2.5 v66 ROM:
    // its delay(n) at $010024CC spins (n − 3) × 6.25 DBF iterations, and its event-counter
    // test ($01003C7E) requires delay(1000) to last 899–1100 µs. That puts a DBF at
    // 3.6–4.4 clocks. It is an assumption for all instructions, not a measured average.
    static let clock = M68KClock.mhz25
    static let clocksPerInstruction = 4
    static let clocksPerMicrosecond = Int(clock.hertz / 1_000_000)
    private var clocks = 0
    private var ethernetDue = 0
    private var opticalDue = 0
    private var microsecondDue = 0

    /// The instructions that span `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int) -> Int {
        (microseconds * clocksPerMicrosecond + clocksPerInstruction - 1) / clocksPerInstruction
    }

    /// Advances device time by one instruction and runs device events that fall due.
    mutating func tick() throws {
        try board.scsiIO(ram: &ram)
        clocks += Self.clocksPerInstruction
        while clocks >= microsecondDue {
            microsecondDue += Self.clocksPerMicrosecond
            board.advanceMicrosecond()
            if board.soundOutputActive { board.soundMicrosecond(ram: ram) }
            if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
        }
        if clocks >= opticalDue, try board.opticalECCStep(ram: &ram) {
            opticalDue = clocks + OpticalController.eccStepClocks
        }
        guard clocks >= ethernetDue else { return }
        ethernetDue = clocks + (try board.ethernetIO(ram: &ram) ?? 500) * Self.clocksPerMicrosecond
    }

    /// How many of the coming `tick` calls do nothing but count time: all those before
    /// the next device event. None while the SCSI controller transfers data, which it
    /// does a burst per instruction.
    var quietInstructions: Int {
        guard board.scsiQuiet else { return 0 }
        var due = min(ethernetDue, microsecondDue + (board.quietMicroseconds - 1) * Self.clocksPerMicrosecond)
        if board.opticalECCPending { due = min(due, opticalDue) }
        // The first tick to reach `due` runs the event.
        return max(1, (due - clocks + Self.clocksPerInstruction - 1) / Self.clocksPerInstruction) - 1
    }

    /// Advances device time by `count` instructions, exactly as that many `tick` calls.
    mutating func advance(instructions count: Int) throws {
        var left = count
        while left > 0 {
            let quiet = min(left, quietInstructions)
            if quiet > 0 {
                clocks += quiet * Self.clocksPerInstruction
                if clocks >= microsecondDue {
                    let crossed = (clocks - microsecondDue) / Self.clocksPerMicrosecond + 1
                    microsecondDue += crossed * Self.clocksPerMicrosecond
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
         floppyDrive: Bool = false) throws {
        let turbo = requested || machine.isTurbo
        guard rom.count == 64 * 1024 || rom.count == 128 * 1024 else { throw MachineError.invalidROM(rom.count) }
        guard (machine == .cube && !turbo) || model == .m68040 else { throw MachineError.needs68040 }
        if let dimensionROM {
            guard !machine.isColor, model == .m68040 else { throw MachineError.needsCube }
            dimension = Dimension(rom: dimensionROM)
        }
        // A 64 KiB image occupies the lower half of the allocated ROM aperture.
        let image = Array(rom) + [UInt8](repeating: 0, count: 128 * 1024 - rom.count)
        color = machine.isColor
        self.turbo = turbo
        self.screen = screen
        ram = [UInt8](repeating: 0, count: (turbo ? 128 : color ? 32 : 64) * 1024 * 1024)
        guard screen == .standard || turbo else { throw MachineError.screenUnsupported }
        if screen == .standard {
            self.rom = image
            video = [UInt8](repeating: 0, count: color ? 2 * 1024 * 1024 : 256 * 1024)
        } else {
            self.rom = try Self.describingScreen(screen, rom: image, turbo: turbo)
            // The picture and the rows the ROM keeps after it, in a power of two.
            let needed = Self.rowBytes(screen, color: color) * (screen.height + Self.spareRows(turbo: turbo))
            video = [UInt8](repeating: 0, count: 1 << (Int.bitWidth - (needed - 1).leadingZeroBitCount))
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

    /// NextBus slot ($Fsxxxxxx) and board ($s0000000, s = 2–7) spaces:
    /// nil when `address` is outside them.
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

    // Arithmetic form of the memory write functions' 4x4 pixel truth tables.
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

    private static func rowBytes(_ screen: ScreenSize, color: Bool) -> Int { color ? screen.width * 2 : screen.width / 4 }
    // Rows of video memory the ROM describes after the picture: to line 910, or 936 on turbo boards.
    private static func spareRows(turbo: Bool) -> Int { turbo ? 104 : 78 }

    /// A copy of `rom` whose description of the display is `screen`.
    ///
    /// The ROM fills in the display's description (`km_coninfo` in its globals, 804 bytes
    /// in) in one function for each pixel format: pixels per 32-bit word, bytes per row,
    /// width, row width, height, and where the picture and the rows after it are. Each
    /// such function for the 1120-pixel display ends by copying two bytes and returning.
    /// That end is moved to unused ROM space, behind instructions that store the new
    /// sizes, and replaced by a jump there, and the ROM's checksum is brought up to date.
    /// Found by their instructions, so it holds for the Rev 2.5 v66 and Rev 3.3 v74 ROMs
    /// alike; a ROM without them is refused.
    static func describingScreen(_ screen: ScreenSize, rom image: [UInt8], turbo: Bool) throws -> [UInt8] {
        func bytes(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
        var rom = image
        var free = 0x1_F000
        let widthStore: [UInt8] = [0x21, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x03, 0x2C] // MOVE.L #1120,812(A0)
        let ending: [UInt8] = [0x11, 0x68, 0x00, 0x09, 0x03, 0x4C]                 // MOVE.B 9(A0),844(A0)
        for start in stride(from: 0, to: image.count - 6, by: 2) {
            // MOVEQ #2 (16-bit color) or #16 (2-bit grey),Dn; MOVE.L Dn,804(A0)
            let pixelsPerWord = Int(image[start + 1])
            guard image[start] & 0xF1 == 0x70, pixelsPerWord == 2 || pixelsPerWord == 16,
                  image[start + 2] == 0x21, image[start + 3] == 0x40 | (image[start] >> 1) & 7,
                  image[start + 4] == 0x03, image[start + 5] == 0x24 else { continue }
            guard let end = stride(from: start, to: min(start + 0x300, image.count - 2), by: 2)
                .first(where: { image[$0] == 0x4E && image[$0 + 1] == 0x75 }) else { continue }
            let body = Array(image[start..<end])
            func offset(of pattern: [UInt8]) -> Int? {
                stride(from: 0, through: body.count - pattern.count, by: 2).first { Array(body[$0..<$0 + pattern.count]) == pattern }
            }
            guard offset(of: widthStore) != nil, let hook = offset(of: ending).map({ start + $0 }) else { continue }
            let row = pixelsPerWord == 2 ? screen.width * 2 : screen.width / 4
            let base = turbo ? 0x0C00_0000 : pixelsPerWord == 2 ? 0x2C00_0000 : Int(videoBase)
            let shown = row * screen.height
            var code: [UInt8] = []
            for (field, value) in [(808, row), (812, screen.width), (816, screen.width), (820, screen.height),
                                   (876, shown), (880, base + shown), (884, base + shown),
                                   (888, row * spareRows(turbo: turbo))] {
                code += [0x21, 0x7C] + bytes(value) + [UInt8(field >> 8), UInt8(field & 0xFF)] // MOVE.L #value,field(A0)
            }
            code += image[hook..<end + 2]
            guard free + code.count <= rom.count, rom[free..<free + code.count].allSatisfy({ $0 == 0 }) else {
                throw MachineError.screenUnsupported
            }
            rom.replaceSubrange(free..<free + code.count, with: code)
            rom.replaceSubrange(hook..<hook + 6, with: [0x4E, 0xF9] + bytes(0x0100_0000 + free)) // JMP
            free += code.count
        }
        guard free > 0x1_F000 else { throw MachineError.screenUnsupported }
        // The ROM's first test compares the CRC-32 of everything after its 30-byte
        // header with the long at 26 (Rev 3.3 v74, $010003CC and $0100418E).
        func checksum(_ rom: [UInt8]) -> [UInt8] {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in rom[30...] {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 != 0 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
            }
            return bytes(Int(~crc))
        }
        if Array(image[26..<30]) == checksum(image) { rom.replaceSubrange(26..<30, with: checksum(rom)) }
        return rom
    }

    /// NeXTSTEP 3.3's kernel has the extent of a turbo board's video memory built in: 2 MiB
    /// on a color board, 936 rows on a monochrome one. It describes what is left after the
    /// picture as the rows behind it, and with a bigger screen that is less than nothing,
    /// which the kernel does not survive (it halted on a fault while starting). This looks
    /// for those two instructions in the first 2 MiB of RAM, where the kernel is loaded
    /// (mk-171.9: $04097FC6 and $040976FC), and gives them this machine's extent.
    /// `NeXTMachine` calls it regularly while a kernel may be loading.
    mutating func extendKernelVideoMemory() {
        let instructions: [(pattern: [UInt8], value: Int)] = [
            // MOVE.L #$200000,D5; SUB.L 72(A1),D5
            ([0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48], video.count),
            // MOVE.L #936,D0; CMPI.W #313,...
            ([0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39], screen.height + Self.spareRows(turbo: true)),
        ]
        for (pattern, value) in instructions {
            let found: Int? = ram.withUnsafeBytes { ram in
                memmem(ram.baseAddress, min(ram.count, 2 << 20), pattern, pattern.count)
                    .map { ram.baseAddress!.distance(to: UnsafeRawPointer($0)) }
            }
            guard let found else { continue }
            for index in 0..<4 { ram[found + 2 + index] = UInt8(truncatingIfNeeded: value >> (24 - index * 8)) }
        }
    }

    /// Pixels in one row of video memory.
    var rowPixels: Int { screen == .standard && !turbo ? Self.colorVideoStride : screen.width }

    /// The RGBA picture of this machine's video memory.
    func rgbaFrame() -> [UInt8] { Self.rgba(video: video, color: color, turbo: turbo, screen: screen) }

    /// The RGBA picture of a copy of video memory. Monochrome: four pixels per byte, most
    /// significant pixel first; zero is white. Color: one big-endian 16-bit word per
    /// pixel, four bits each of red, green and blue from the top and four unused bits.
    /// A row holds 1152 pixels, or just the 1120 shown on a turbo board
    /// or the width of another screen size.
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
        case .m68030: self = .m68030(MC68030())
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
    private static let motionInterval = 100_000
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
            motionDue = instructions + Self.motionInterval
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
         floppyDrive: Bool = false) throws {
        self.model = model
        cdROMID = scsiTargets.keys.sorted().first { scsiTargets[$0]!.isRemovable }
        bus = try NeXTBus(rom: rom, model: model, machine: machine, turbo: turbo, screen: screen,
                          scsiTargets: scsiTargets, dimensionROM: dimensionROM, floppyDrive: floppyDrive)
        hasDimension = bus.dimension != nil
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    func reset() throws {
        cpu = Processor(model)
        instructions = 0
        previousInterruptLevel = 0
        inputQueue.removeAll()
        motion = (0, 0)
        motionDue = 0
        dimensionSynced = 0
        skippedSinceSync = 0
        bus.dimension?.reset()
        bus.dimensionIdle = false
        bus.resetDevices()
        try cpu.reset(memory: &bus)
    }

    // A NeXTdimension board runs its i860 for the time each batch of 68k instructions
    // took, so the batches are kept short: this many instructions, 82 µs of machine time.
    private let hasDimension: Bool
    private var dimensionSynced = 0
    private static let dimensionBatch = 512
    // Instructions of an idle loop passed over since the board last caught up.
    private var skippedSinceSync = 0
    private static let nanosecondsPerInstruction = NeXTBus.clocksPerInstruction * 1000 / NeXTBus.clocksPerMicrosecond

    /// Lets the board catch up with the instructions run since the last call, and its
    /// interrupt request reach the host.
    private func syncDimension() {
        let elapsed = instructions - dimensionSynced
        if elapsed > 0 {
            let worked = bus.dimension!.advance(nanoseconds: elapsed * Self.nanosecondsPerInstruction)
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
        guard bus.dimensionIdle else { return Self.dimensionBatch }
        return max(Self.dimensionBatch, bus.dimension!.nanosecondsToRetrace / Self.nanosecondsPerInstruction)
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
    // and until when. A kernel is loaded after the ROM has run.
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
                if pc < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(pc) {
                    kernelChecksEnd = instructions + Self.kernelLoadTime
                }
                if instructions < kernelChecksEnd { bus.extendKernelVideoMemory() }
            }
            let writes = bus.memoryWrites
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            if hasDimension { syncDimension() }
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
        if hasDimension { syncDimension() }
    }

    /// The reference for `run`: one instruction, one device tick and one look at the
    /// interrupt lines at a time. Tests compare the two.
    func runStepwise(instructions limit: Int) throws {
        for _ in 0..<max(0, limit) {
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            if hasDimension { syncDimension() }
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
        if hasDimension { syncDimension() }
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
