// A folder of the Mac's that NeXTSTEP finds by itself. From CLEANROOM_SPEC.md, sections 1 and 2.
// Manual: none; NeXT's autonfsmount(8) says how a folder in NetInfo comes to be under /Net.

import Foundation
import os
import UserModeNetwork

/// What the application has of it: which folder it is, and whether the guest may change it. Both may be
/// set at any time, also while the guest has the folder open.
public final class SharedFolder: Sendable {
    /// What the guest mounts: it is /Net/mac/Shared there.
    public static let path = "/Shared", guestPath = "/Net/mac/Shared"

    private struct Settings { var folder: URL?, isReadOnly: Bool }
    private let settings: OSAllocatedUnfairLock<Settings>
    /// Used on `queue` alone. A folder may be on a slow disk: the network does not wait for it.
    private let files = OSAllocatedUnfairLock(uncheckedState: (server: FileProtocol(), folder: URL?.none))
    private let queue = DispatchQueue(label: "MacXT shared folder", qos: .userInitiated)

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

    /// The server as it is to be for the next call. A folder that is not there, on a disk that was
    /// taken out for one, is looked for again each time.
    private func answer(_ call: RemoteCall, _ how: (FileProtocol) -> (RemoteCall) -> RemoteProgram.Answer) -> RemoteProgram.Answer {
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

    var programs: [RemoteProgram] {
        [
            RemoteProgram(number: 100_003, version: 2, port: 2049, changing: FileProtocol.changing, queue: queue) { self.answer($0, FileProtocol.files) },
            RemoteProgram(number: 100_005, version: 1, port: 635, queue: queue) { self.answer($0, FileProtocol.mount) },
        ]
    }
}

public extension UserNetwork {
    /// Has the guest find the folder. To be called before it starts.
    func attach(_ shared: SharedFolder) {
        shared.programs.forEach(add)
        announce(folder: SharedFolder.path)
    }
}
