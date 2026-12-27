import Foundation
import SharedFolder
import UserModeNetwork
import Testing
@testable import MacXTCore

@Test func sharedFolderRPCAdapterPreservesAnswers() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let shared = SharedFolder(folder)
    let programs = sharedFolderPrograms(shared)
    let network = UserNetwork(nameServer: "127.0.0.1")
    network.attach(shared)
    defer { network.stop() }
    #expect(SharedFolder.changingProcedures == [2, 8, 9, 10, 11, 12, 13, 14, 15])
    let arguments = XDRWriter().string(SharedFolder.path).bytes[...]
    let call = RemoteCall(procedure: 1, user: 20, group: 30, arguments: arguments)
    guard case let .result(bytes) = programs[1].answer(call) else {
        Issue.record("Mount result was not translated")
        return
    }
    #expect(bytes.count == 36)
    #expect(Array(bytes.prefix(4)) == [0, 0, 0, 0])
    #expect(programs[1].answer(.init(procedure: 1, user: 20, group: 30, arguments: [])) == .garbage)
    #expect(programs[0].answer(.init(procedure: 99, user: 20, group: 30, arguments: [])) == .noSuchProcedure)
    #expect(programs[0].answer(.init(procedure: 0, user: 20, group: 30, arguments: [])) == .result([]))
    shared.folder = nil
    guard case let .result(missing) = programs[1].answer(call) else {
        Issue.record("Missing-folder result was not translated")
        return
    }
    #expect(missing == [0, 0, 0, 2])
}
