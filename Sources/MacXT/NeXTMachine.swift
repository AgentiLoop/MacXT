import Foundation
import M68K

enum CPUModel: String, CaseIterable, Identifiable {
    case m68000 = "68000", m68020 = "68020", m68030 = "68030", m68040 = "68040"
    var id: String { rawValue }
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

/// Non-turbo monochrome physical memory. Devices and write-function aliases are not implemented yet.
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
    // Next, limit, start, stop: Previous ioMemTabNEXT.c 127–131 / dma.c 260–298.
    // Pointer storage only; DMA control/transfer is not implemented. Zero on reset
    // is an emulator default, not a verified hardware reset value.
    private var videoDMAPointers = [UInt32](repeating: 0, count: 4)

    var interruptLevel: Int { board.interruptLevel }

    init(rom: Data, model: CPUModel = .m68040) throws {
        guard rom.count == 64 * 1024 || rom.count == 128 * 1024 else { throw MachineError.invalidROM(rom.count) }
        // A 64 KiB image occupies the lower half of the allocated ROM aperture.
        self.rom = Array(rom) + [UInt8](repeating: 0, count: 128 * 1024 - rom.count)
        board = BoardRegisters(model: model)
    }

    mutating func resetDevices() {
        board.reset()
        videoDMAPointers = [UInt32](repeating: 0, count: 4)
    }

    func readByte(at address: UInt32) throws -> UInt8 {
        if address < 0x0002_0000 { return rom[Int(address)] }
        if (0x0100_0000..<0x0102_0000).contains(address) { return rom[Int(address - 0x0100_0000)] }
        if (Self.ramBase..<0x0800_0000).contains(address) { return ram[Int(address - Self.ramBase)] }
        if (Self.videoBase..<0x0B04_0000).contains(address) { return video[Int(address - Self.videoBase)] }
        if board.contains(address) { return try board.readByte(at: address) }
        throw MachineError.unmapped(address, write: false)
    }

    func readWord(at address: UInt32) throws -> UInt16 {
        try UInt16(readByte(at: address)) << 8 | UInt16(readByte(at: address &+ 1))
    }

    func readLong(at address: UInt32) throws -> UInt32 {
        // Only aligned long accesses are supported for this register subset.
        if (0x0200_4180..<0x0200_4190).contains(address), address & 3 == 0 {
            return videoDMAPointers[Int((address - 0x0200_4180) / 4)]
        }
        return try UInt32(readWord(at: address)) << 16 | UInt32(readWord(at: address &+ 2))
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        if address < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(address) {
            throw MachineError.readOnly(address)
        }
        if (Self.ramBase..<0x0800_0000).contains(address) { ram[Int(address - Self.ramBase)] = value; return }
        if (Self.videoBase..<0x0B04_0000).contains(address) { video[Int(address - Self.videoBase)] = value; return }
        if board.contains(address) { try board.writeByte(value, at: address); return }
        throw MachineError.unmapped(address, write: true)
    }

    mutating func writeWord(_ value: UInt16, at address: UInt32) throws {
        try writeByte(UInt8(truncatingIfNeeded: value >> 8), at: address)
        try writeByte(UInt8(truncatingIfNeeded: value), at: address &+ 1)
    }

    mutating func writeLong(_ value: UInt32, at address: UInt32) throws {
        if (0x0200_4180..<0x0200_4190).contains(address), address & 3 == 0 {
            videoDMAPointers[Int((address - 0x0200_4180) / 4)] = value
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

    init(rom: Data, model: CPUModel) throws {
        self.model = model
        bus = try NeXTBus(rom: rom, model: model)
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
        }
    }
}
