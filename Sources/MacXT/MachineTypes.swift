import Foundation
import M68K

/// Virtual CPU and memory throughput relative to the existing instruction-time model,
/// not a claim about physical bus cycles. Peripheral clocks keep their original rate.
enum MachineSpeed: Int, CaseIterable, Sendable {
    case normal = 1, double = 2, quadruple = 4

    var deviceClocksPerInstruction: Int { NeXTBus.clocksPerInstruction / rawValue }
    var nanosecondsPerInstruction: Int { deviceClocksPerInstruction * 1000 / NeXTBus.clocksPerMicrosecond }
}

/// The board a 68040 runs on; the other CPUs always use the cube's monochrome board.
/// The four 68040 boards offered here are the cube and the colour station, each standard
/// or turbo. The turbo boards need a turbo ROM (Rev 3.x). There is no color cube: a cube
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
        case .needs68040: return "MacXT supports only 68040 machines."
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
