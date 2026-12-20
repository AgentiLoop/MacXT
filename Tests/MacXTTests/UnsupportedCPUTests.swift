import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(arguments: ["68000", "68020", "68030", ""])
func unsupportedCPUIdentifiersAreRejected(identifier: String) {
    #expect(CPUModel(rawValue: identifier) == nil)
}

@Test func availableCPUModelsAreThe68040AndThe68060() {
    #expect(CPUModel.allCases == [.m68040, .m68060])
    #expect(CPUModel(rawValue: "68040") == .m68040 && CPUModel(rawValue: "68060") == .m68060)
    #expect(CPUModel.m68040.id == "68040" && CPUModel.m68060.id == "68060")
}
