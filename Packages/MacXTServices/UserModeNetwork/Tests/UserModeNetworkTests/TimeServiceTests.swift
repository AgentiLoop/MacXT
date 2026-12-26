import Foundation
import Testing
@testable import UserModeNetwork

@Test func timeRepliesUseTheRequestMode() {
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    for mode: UInt8 in 0..<8 {
        var request = [UInt8](repeating: 0, count: 48)
        request[0] = 0x18 | mode
        request[2] = 6
        request.replaceSubrange(40..<48, with: [1, 2, 3, 4, 5, 6, 7, 8])
        network.queue.sync {
            network.engine.timeOfDay(Fields(request), asked: UserNetwork.gateway,
                                     by: (UserNetwork.guest, 123))
        }
        let reply = network.receive()
        if mode == 1 || mode == 3 {
            #expect(reply != nil)
            if let reply {
                #expect(reply[42] == 0x18 | (mode == 1 ? 2 : 4))
                #expect(Array(reply[66..<74]) == Array(request[40..<48]))
            }
        } else {
            #expect(reply == nil)
        }
    }
}
