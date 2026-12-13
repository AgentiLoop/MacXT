// Clean-room machine speed, board type, bus error and machine error types for MacXT,
// written from CLEANROOM_SPEC.md (2.2) only.

import M68K

/// The Super Charger setting: how many times faster than the board's own clock the CPU runs.
/// Device clocks never change; a faster CPU simply spends fewer of them per instruction.
enum MachineSpeed: Int, CaseIterable {
    case normal = 1, double = 2, quadruple = 4

    var deviceClocksPerInstruction: Int { 4 / rawValue }

    /// Bytes the SCSI DMA moves per service: the real 16-byte burst at 1×; a pretend
    /// 1024- or 2048-byte buffer under the Super Charger.
    var scsiBurstBytes: Int { self == .normal ? 16 : 512 * rawValue }
}

/// The four NeXT boards MacXT builds, named as the menus show them.
enum MachineType: String, CaseIterable, Identifiable {
    var id: String { rawValue }


    case cube = "NeXTcube"
    case colorStation = "NeXTstation Color"
    case cubeTurbo = "NeXTcube Turbo"
    case colorStationTurbo = "NeXTstation Turbo Color"

    /// The board as a pair of traits.
    private var traits: (color: Bool, turbo: Bool) {
        switch self {
        case .cube: (false, false)
        case .colorStation: (true, false)
        case .cubeTurbo: (false, true)
        case .colorStationTurbo: (true, true)
        }
    }

    var isColor: Bool { traits.color }
    var isTurbo: Bool { traits.turbo }

    init(color: Bool, turbo: Bool) {
        switch (color, turbo) {
        case (false, false): self = .cube
        case (true, false): self = .colorStation
        case (false, true): self = .cubeTurbo
        case (true, true): self = .colorStationTurbo
        }
    }
}

/// A guest bus error: the 68040 turns it into an access-fault exception.
struct NeXTBusError: M68KAccessFault, Equatable {
    var address: UInt32
    var write: Bool

    var faultAddress: UInt32 { address }
    var faultIsWrite: Bool { write }
}

/// Host-side conditions that refuse a machine or stop the emulation.
enum MachineError: Error, Equatable, CustomStringConvertible {
    case invalidROM(Int)
    case needs68040
    case screenUnsupported
    case needsCube
    case dimensionScreenUnsupported
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    var description: String {
        let at = { (address: UInt32) in "$" + hex8(address) }
        switch self {
        case .invalidROM(let size):
            return "Expected a 64 or 128 KiB ROM; received \(size) bytes."
        case .needs68040:
            return "MacXT supports only 68040 machines."
        case .screenUnsupported:
            return "Another screen size needs a 68040 and a ROM that describes the screen as Rev 2.5 v66 and Rev 3.3 v74 do."
        case .needsCube:
            return "A NeXTdimension board needs a NeXTcube with a 68040."
        case .dimensionScreenUnsupported:
            return "The NeXTdimension board's software is not NeXTSTEP 3.3's: another screen size cannot be given to it."
        case .unmapped(let address, let write):
            return "Unimplemented \(write ? "write" : "read") at " + at(address)
        case .readOnly(let address):
            return "ROM write at " + at(address)
        }
    }
}

/// Eight uppercase hexadecimal digits.
private func hex8(_ value: UInt32) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: 8 - digits.count) + digits
}
