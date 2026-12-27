// A folder of the Mac's that NeXTSTEP finds by itself. From CLEANROOM_SPEC.md, sections 1 and 2.
// Manual: none; NeXT's autonfsmount(8) says how a folder in NetInfo comes to be under /Net.

import Foundation
import os

/// What the application has of it: which folder it is, and whether the guest may change it.
public final class SharedFolder: Sendable {
    public static let path = "/Shared", guestPath = "/Net/mac/Shared"

    /// Protocol input without a dependency on a network transport.
    public struct Call: Sendable {
        public let procedure: UInt32, user: UInt32, group: UInt32
        public let arguments: ArraySlice<UInt8>

        public init(procedure: UInt32, user: UInt32, group: UInt32, arguments: ArraySlice<UInt8>) {
            (self.procedure, self.user, self.group, self.arguments) = (procedure, user, group, arguments)
        }
    }
    public enum Answer: Equatable, Sendable { case result([UInt8]), noSuchProcedure, garbage }
    public static let changingProcedures = FileProtocol.changing

    private struct Settings { var folder: URL?, isReadOnly: Bool }
    private let settings: OSAllocatedUnfairLock<Settings>
    private let files = OSAllocatedUnfairLock(uncheckedState: (server: FileProtocol(), folder: URL?.none))

    public init(_ folder: URL?, isReadOnly: Bool = false) {
        settings = .init(initialState: Settings(folder: folder, isReadOnly: isReadOnly))
    }

    /// nil: none for now.
    public var folder: URL? {
        get { settings.withLock { $0.folder } }
        set { settings.withLock { $0.folder = newValue } }
    }
    public var isReadOnly: Bool {
        get { settings.withLock { $0.isReadOnly } }
        set { settings.withLock { $0.isReadOnly = newValue } }
    }

    /// Transport adapters should dispatch these calls off the network queue.
    public func files(_ call: Call) -> Answer { answer(call, FileProtocol.files) }
    public func mount(_ call: Call) -> Answer { answer(call, FileProtocol.mount) }

    /// The server as it is to be for the next call. A folder that is not there, on a disk that was
    /// taken out for one, is looked for again each time.
    private func answer(_ call: Call, _ how: (FileProtocol) -> (Call) -> Answer) -> Answer {
        let wanted = settings.withLock { $0 }
        return files.withLockUnchecked { files in
            if files.server.tree == nil || files.folder != wanted.folder {
                files.server.tree = wanted.folder.flatMap { FileTree($0.path) }
                files.folder = wanted.folder
            }
            files.server.isReadOnly = wanted.isReadOnly
            return how(files.server)(call)
        }
    }
}
