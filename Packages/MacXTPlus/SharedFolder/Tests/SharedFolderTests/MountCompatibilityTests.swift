import Foundation
import Testing
@testable import SharedFolder

@Test func mountExportAliasesMatchPre2() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let shared = SharedFolder(folder)
    let expected = SharedFolder.Answer.result(XDRWriter().long(1).string("/Shared").long(0).long(0).bytes)
    for procedure: UInt32 in [5, 6] {
        #expect(shared.mount(.init(procedure: procedure, user: 20, group: 30, arguments: [])) == expected)
    }
    shared.folder = nil
    for procedure: UInt32 in [5, 6] {
        #expect(shared.mount(.init(procedure: procedure, user: 20, group: 30, arguments: [])) == .result([0, 0, 0, 0]))
    }
    #expect(shared.mount(.init(procedure: 7, user: 20, group: 30, arguments: [])) == .noSuchProcedure)
}
