import Foundation
import Testing
@testable import MacXTCore

@MainActor @Test func theSharedFolderIsPartOfTheSetup() throws {
    let folder = FileManager.default.temporaryDirectory
    let session = EmulatorSession(arguments: ["MacXT"])
    #expect(session.sharedFolder == nil && session.setup.shared == nil && session.setup.sharedReadOnly == nil)
    let cli = EmulatorSession(arguments: ["MacXT", "--share", folder.path, "--share-read-only"])
    #expect(cli.sharedFolder?.path == folder.path && cli.sharedReadOnly)
    session.setup = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(cli.setup))
    #expect(session.sharedFolder?.path == folder.path && session.sharedReadOnly)
    #expect(EmulatorSession(arguments: ["MacXT", "--share", "/no/such/folder"]).notice?.contains("no folder") == true)
}
