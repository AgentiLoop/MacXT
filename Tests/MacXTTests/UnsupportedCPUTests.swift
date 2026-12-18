import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(arguments: ["68000", "68020", "68030", "68060", ""])
func unsupportedCPUIdentifiersAreRejected(identifier: String) {
    #expect(CPUModel(rawValue: identifier) == nil)
}

@Test func availableCPUModelsContainOnly68040() {
    #expect(CPUModel.allCases == [.m68040])
    #expect(CPUModel(rawValue: "68040") == .m68040)
    #expect(CPUModel.m68040.id == "68040")
}
