// CPU model choices and the thin 68040 processor wrapper for MacXT,
// written from CLEANROOM_SPEC.md (2.1) only.
// Manual: Motorola MC68040 User's Manual (MC68040UM); the core itself is ../M68K.

import M68K

/// The processor of a machine: the 68040, or the M68K package's MC68060, a superset of the
/// 68040 that keeps every 68040 register and instruction, so it fits the same NeXT boards.
/// No other name makes a model, so a setup that names another does not decode.
public enum CPUModel: String, Identifiable, Codable, Sendable {
    //case m68000 = "68000"
    //case m68020 = "68020"
    //case m68030 = "68030"
    case m68040 = "68040"
    case m68060 = "68060"

    public var id: String { rawValue }
    /// Whether this processor runs on a 68040 board: both models do.
    public var fits68040Board: Bool { true }
    /// The name the user sees, e.g. in System Info.
    public var displayName: String { "Motorola " + rawValue }
}

extension CPUModel: CaseIterable {
    /// What the app offers.
    public static var allCases: [CPUModel] { [.m68040, .m68060] }
}

/// Efficiency mode: which processors pass over the guest's wait loops as device time where
/// that leaves the guest exactly as running them would (NeXTMachine.efficient).
public enum EfficiencyMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "off", mc68060 = "060", all = "all"

    public var id: String { rawValue }
    public func applies(to model: CPUModel) -> Bool {
        switch self {
        case .off: false
        case .mc68060: model == .m68060
        case .all: true
        }
    }
}

/// The CPU of a NeXT board: a 68040 core driven through the board's bus.
public struct Processor {
    /// D0–D7, A0–A7 (A7 as the current stack pointer) and the status register.
    public struct Registers: Equatable, CustomStringConvertible, Sendable {
        public var data: [UInt32]
        public var address: [UInt32]
        public var status: UInt16

        public var description: String {
            let hex = { (letter: String, values: [UInt32]) in
                values.indices.map { "\(letter)\($0)=$" + String(values[$0], radix: 16, uppercase: true) }
            }
            return (hex("D", data) + hex("A", address) + ["SR=$" + String(status, radix: 16, uppercase: true)])
                .joined(separator: " ")
        }
    }

    var m68040: MC68040

    /// The core as an `MC68040` value; for the 68060 it is an `MC68060`'s core, which keeps its
    /// MC68060 model (PCR, BUSCR, PLPA, LPSTOP) while every 68040 path in MacXT works on it.
    init(_ model: CPUModel) {
        switch model {
        case .m68040: m68040 = MC68040()
        case .m68060: m68040 = MC68060().mc68040Core
        }
    }

    var programCounter: UInt32 { m68040.programCounter }
    /// What the running core is, read from the core itself: an MC68060 answers its PCR.
    var coreDescription: String {
        guard let configuration = m68040.mc68060ProcessorConfiguration else { return "MC68040 core" }
        return String(format: "MC68060 core, PCR=$%08X", configuration)
    }
    var isStopped: Bool { m68040.isStopped }

    var registerSnapshot: Registers {
        let core = m68040
        return Registers(data: (0..<8).map { core[data: $0] },
                         address: (0..<8).map { core[address: $0] },
                         status: core.statusRegister)
    }

    mutating func reset(memory bus: inout NeXTBus) throws {
        try m68040.reset(memory: &bus)
    }

    /// One instruction; answers where the CPU went next. Through M68K's `run`, which does what
    /// `step` does but runs the common simple instructions in place, without copying the
    /// processor.
    @discardableResult @inline(__always)
    mutating func step(memory bus: inout NeXTBus) throws -> UInt32 {
        var done = 0
        try m68040.run(memory: &bus, instructions: 1, executed: &done)
        return m68040.programCounter
    }

    /// With `routines`, the guest loops `HostRoutines` knows are run as host code.
    @inline(__always)
    mutating func run(memory bus: inout NeXTBus, instructions limit: Int, executed done: inout Int,
                      routines: Bool = false, blocks: MC68040BlockCache? = nil) throws {
        if routines {
            try m68040.run(memory: &bus, instructions: limit, executed: &done, routines: HostRoutines(), blocks: blocks)
        } else {
            try m68040.run(memory: &bus, instructions: limit, executed: &done, routines: NoHostRoutines(), blocks: blocks)
        }
    }

    @discardableResult
    mutating func interrupt(level: Int, memory bus: inout NeXTBus) throws -> Bool {
        try m68040.interrupt(level: level, memory: &bus)
    }
}
