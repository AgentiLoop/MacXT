import Foundation
import Testing
@testable import MacXT

@Test(arguments: [CPUModel.m68000, .m68020, .m68030])
func unsupportedCPUsAreRejected(model: CPUModel) throws {
    let rom = Data(repeating: 0, count: 64 * 1024)
    #expect {
        try NeXTMachine(rom: rom, model: model)
    } throws: { error in
        guard case MachineError.needs68040 = error else { return false }
        return true
    }
}
