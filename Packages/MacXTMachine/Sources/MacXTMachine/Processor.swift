// Clean-room CPU model choices and the thin 68040 processor wrapper for MacXT,
// written from CLEANROOM_SPEC.md (2.1) only.
// Manual: Motorola MC68040 User's Manual (MC68040UM); the core itself is ../M68K.

import M68K

/// The processor families a saved setup may name. Only the 68040 can be chosen today; the
/// older names stay decodable so setups written by earlier versions still load.
public enum CPUModel: String, Identifiable, Codable, Sendable {
    //case m68000 = "68000"
    //case m68020 = "68020"
    //case m68030 = "68030"
    case m68040 = "68040"

    public var id: String { rawValue }
}

extension CPUModel: CaseIterable {
    /// What the app offers: a single choice.
    public static var allCases: [CPUModel] { [.m68040] }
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

    init(_ model: CPUModel) {
        precondition(model == .m68040, "MacXT supports only the 68040.")
        m68040 = MC68040()
    }

    var programCounter: UInt32 { m68040.programCounter }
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

    /// One instruction; answers where the CPU went next.
    @discardableResult @inline(__always)
    mutating func step(memory bus: inout NeXTBus) throws -> UInt32 {
        try m68040.step(memory: &bus)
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
