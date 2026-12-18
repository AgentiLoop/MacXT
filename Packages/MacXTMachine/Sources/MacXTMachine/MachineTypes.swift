// Clean-room board type, bus error and machine error types for MacXT,
// written from CLEANROOM_SPEC.md (2.2) only.
// Manual: none; these are MacXT's own types. What each board has is its module's
//   (Packages/MacXTBoard/NeXTcube and NeXTstation, each with a CLEANROOM_SPEC.md).

import M68K
import NeXTBoardFacts
import NeXTcube
import NeXTstation

/// The four NeXT boards MacXT builds, named as the menus show them.
public enum MachineType: String, CaseIterable, Identifiable, Codable, Sendable {
    public var id: String { rawValue }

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

    public var isColor: Bool { traits.color }
    public var isTurbo: Bool { traits.turbo }

    /// What this board has and where, from the board's own module (NeXTcube, NeXTstation).
    var facts: BoardFacts {
        isColor ? StationBoard.facts(turbo: isTurbo) : CubeBoard.facts(turbo: isTurbo)
    }

    public init(color: Bool, turbo: Bool) {
        switch (color, turbo) {
        case (false, false): self = .cube
        case (true, false): self = .colorStation
        case (false, true): self = .cubeTurbo
        case (true, true): self = .colorStationTurbo
        }
    }
}

/// A guest bus error: the 68040 turns it into an access-fault exception.
public struct NeXTBusError: M68KAccessFault, Equatable {
    public var address: UInt32
    public var write: Bool

    public init(address: UInt32, write: Bool) {
        self.address = address
        self.write = write
    }

    public var faultAddress: UInt32 { address }
    public var faultIsWrite: Bool { write }
}

/// Host-side conditions that refuse a machine or stop the emulation.
public enum MachineError: Error, Equatable, CustomStringConvertible {
    case invalidROM(Int)
    case needs68040
    case screenUnsupported
    case needsCube
    case dimensionScreenUnsupported
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    public var description: String {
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
