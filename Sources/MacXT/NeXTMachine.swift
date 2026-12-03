import Foundation
import M68K

enum CPUModel: String, CaseIterable, Identifiable {
    case m68000 = "68000", m68020 = "68020", m68030 = "68030", m68040 = "68040"
    var id: String { rawValue }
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
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    var description: String {
        switch self {
        case .invalidROM(let size): return "Expected a 64 or 128 KiB non-turbo ROM; received \(size) bytes."
        case .unmapped(let address, let write):
            return String(format: "Unimplemented %@ at $%08X", write ? "write" : "read", address)
        case .readOnly(let address): return String(format: "ROM write at $%08X", address)
        }
    }
}

/// Non-turbo monochrome physical memory, including memory-write-function aliases.
struct NeXTBus: M68KBus {
    static let ramBase: UInt32 = 0x0400_0000
    static let videoBase: UInt32 = 0x0B00_0000
    static let videoWidth = 1120
    static let videoHeight = 832
    static let videoStride = 288
    let rom: [UInt8]
    var ram = [UInt8](repeating: 0, count: 64 * 1024 * 1024)
    var video = [UInt8](repeating: 0, count: 256 * 1024)
    private var board: BoardRegisters
    // Previous src/cpu/memory.c 1161–1172: every machine except the 68030 NeXT
    // Computer maps the 128 KiB device bank again at $02100000 (BMAP boards).
    private let mirrorsDeviceSpace: Bool
    // NBIC at $02020000–$0202FFFF, Previous src/nbic.c 29–36 and 146–244 (itomato
    // HEAD 3c34677), mapped on every non-Station machine (src/cpu/memory.c 1189–1193).
    // Zero after reset is an emulator default; nbic.c defines no reset value.
    private var nbicControl: UInt32 = 0
    private var nbicID: UInt32 = 0
    // CPU-board slot registers (src/nbic.c 255–280). Interrupt status stays clear:
    // no NextBus board is modeled (src/NextBus.cpp 178–186).
    private var nbicInterruptMask: UInt8 = 0

    var interruptLevel: Int { board.interruptLevel }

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
        }
        if clocks >= opticalDue, try board.opticalECCStep(ram: &ram) {
            opticalDue = clocks + OpticalController.eccStepClocks
        }
        guard clocks >= ethernetDue else { return }
        ethernetDue = clocks + (try board.ethernetIO(ram: &ram) ?? 500) * Self.clocksPerMicrosecond
    }

    /// `scsiTargets` maps SCSI IDs 0–6 to attached devices.
    init(rom: Data, model: CPUModel = .m68040, scsiTargets: [Int: SCSITarget] = [:]) throws {
        guard rom.count == 64 * 1024 || rom.count == 128 * 1024 else { throw MachineError.invalidROM(rom.count) }
        // A 64 KiB image occupies the lower half of the allocated ROM aperture.
        self.rom = Array(rom) + [UInt8](repeating: 0, count: 128 * 1024 - rom.count)
        board = BoardRegisters(model: model, rom: self.rom, scsiTargets: scsiTargets)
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

    mutating func resetDevices() {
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
        if (0x0C00_0000..<0x1000_0000).contains(address), address & 0x00FF_FFFF < 0x0004_0000 {
            return (Self.videoBase | (address & 0x0003_FFFF), (address >> 24) & 3)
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

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        if address < 0x0002_0000 { return rom[Int(address)] }
        if (0x0100_0000..<0x0102_0000).contains(address) { return rom[Int(address - 0x0100_0000)] }
        if (Self.ramBase..<0x0800_0000).contains(address) { return ram[Int(address - Self.ramBase)] }
        if (Self.videoBase..<0x0B04_0000).contains(address) { return video[Int(address - Self.videoBase)] }
        if let alias = writeFunction(at: address) { return alias.function == 0 ? 0xFF : 0 }
        let device = deviceAddress(address)
        if board.contains(device) { return try board.readByte(at: device) }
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

    mutating func readWord(at address: UInt32) throws -> UInt16 {
        try UInt16(readByte(at: address)) << 8 | UInt16(readByte(at: address &+ 1))
    }

    mutating func readLong(at address: UInt32) throws -> UInt32 {
        // DMA controller registers support only aligned long accesses.
        if let value = board.readDMALong(at: deviceAddress(address)) { return value }
        return try UInt32(readWord(at: address)) << 16 | UInt32(readWord(at: address &+ 2))
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        if address < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(address) {
            throw MachineError.readOnly(address)
        }
        if (Self.ramBase..<0x0800_0000).contains(address) { ram[Int(address - Self.ramBase)] = value; return }
        if (Self.videoBase..<0x0B04_0000).contains(address) { video[Int(address - Self.videoBase)] = value; return }
        if let alias = writeFunction(at: address) {
            let old = try readByte(at: alias.target)
            try writeByte(combinedByte(old: old, new: value, function: alias.function), at: alias.target)
            return
        }
        let device = deviceAddress(address)
        if board.contains(device) { try board.writeByte(value, at: device); return }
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
        try writeByte(UInt8(truncatingIfNeeded: value >> 8), at: address)
        try writeByte(UInt8(truncatingIfNeeded: value), at: address &+ 1)
    }

    mutating func writeLong(_ value: UInt32, at address: UInt32) throws {
        let device = deviceAddress(address)
        if try board.writeDMALong(value, at: device) { return }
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

    /// Four pixels per byte, most significant pixel first; zero is white.
    func rgbaFrame() -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: Self.videoWidth * Self.videoHeight * 4)
        for y in 0..<Self.videoHeight {
            for x in 0..<Self.videoWidth {
                let packed = video[y * Self.videoStride + x / 4]
                let shade = 255 - ((packed >> (6 - (x % 4) * 2)) & 3) * 85
                let offset = (y * Self.videoWidth + x) * 4
                pixels[offset] = shade
                pixels[offset + 1] = shade
                pixels[offset + 2] = shade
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

    init(rom: Data, model: CPUModel, scsiTargets: [Int: SCSITarget] = [:]) throws {
        self.model = model
        bus = try NeXTBus(rom: rom, model: model, scsiTargets: scsiTargets)
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    func reset() throws {
        cpu = Processor(model)
        instructions = 0
        previousInterruptLevel = 0
        bus.resetDevices()
        try cpu.reset(memory: &bus)
    }

    func run(instructions limit: Int) throws {
        for _ in 0..<max(0, limit) {
            let level = bus.interruptLevel
            // The library accepts a level-7 request regardless of SR's mask. Present
            // it only on a transition to 7, not repeatedly while the line stays high.
            if level != 0 && (level != 7 || previousInterruptLevel != 7) {
                try cpu.interrupt(level: level, memory: &bus)
            }
            previousInterruptLevel = level
            if cpu.isStopped { break }
            try cpu.step(memory: &bus)
            instructions += 1
            try bus.tick()
        }
    }
}
