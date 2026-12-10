import M68K

// Legacy identifiers remain decodable so saved setups can report an unsupported CPU.
enum CPUModel: String, CaseIterable, Identifiable {
    case m68000 = "68000", m68020 = "68020", m68030 = "68030", m68040 = "68040"
    static let allCases: [CPUModel] = [.m68040]
    var id: String { rawValue }
}

/// MacXT runs only the MC68040; instruction semantics belong to the CPU library.
struct Processor {
    var m68040 = MC68040()

    init(_ model: CPUModel) {
        precondition(model == .m68040, "MacXT supports only the 68040.")
    }

    var programCounter: UInt32 { m68040.programCounter }

    var registerSnapshot: (data: [UInt32], address: [UInt32], status: UInt16) {
        ((0..<8).map { m68040[data: $0] }, (0..<8).map { m68040[address: $0] }, m68040.statusRegister)
    }

    var isStopped: Bool { m68040.isStopped }

    mutating func reset(memory: inout NeXTBus) throws {
        try m68040.reset(memory: &memory)
    }

    @discardableResult mutating func step(memory: inout NeXTBus) throws -> UInt32 {
        try m68040.step(memory: &memory)
        return m68040.programCounter
    }

    mutating func run(memory: inout NeXTBus, instructions count: Int, executed: inout Int) throws {
        try m68040.run(memory: &memory, instructions: count, executed: &executed)
    }

    mutating func interrupt(level: Int, memory: inout NeXTBus) throws {
        _ = try m68040.interrupt(level: level, memory: &memory)
    }
}
