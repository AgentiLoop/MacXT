// RPC registration and translation are owned by Core; SharedFolder handles only its protocol.
import Foundation
import SharedFolder
import UserModeNetwork

public extension UserNetwork {
    func attach(_ shared: SharedFolder) {
        sharedFolderPrograms(shared).forEach(add)
        announce(folder: SharedFolder.path)
    }
}

func sharedFolderPrograms(_ shared: SharedFolder) -> [RemoteProgram] {
    let queue = DispatchQueue(label: "MacXT shared folder", qos: .userInitiated)
    func program(number: UInt32, version: UInt32, port: UInt16, changing: Set<UInt32> = [],
                 answer: @escaping @Sendable (SharedFolder.Call) -> SharedFolder.Answer) -> RemoteProgram {
        RemoteProgram(number: number, version: version, port: port, changing: changing, queue: queue) { call in
            let result = answer(SharedFolder.Call(procedure: call.procedure, user: call.user, group: call.group, arguments: call.arguments))
            switch result {
            case let .result(bytes): return .result(bytes)
            case .noSuchProcedure: return .noSuchProcedure
            case .garbage: return .garbage
            }
        }
    }
    return [
        program(number: 100_003, version: 2, port: 2049, changing: SharedFolder.changingProcedures, answer: shared.files),
        program(number: 100_005, version: 1, port: 635, answer: shared.mount)
    ]
}
