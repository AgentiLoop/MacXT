import Testing
@testable import UserModeNetwork

@Test func bootRequestsAreOnlyAnsweredForGatewayAndBroadcasts() {
    let destinations: [(UInt32, Bool)] = [
        (UserNetwork.gateway, true), (0xFFFF_FFFF, true),
        (UserNetwork.network | ~UserNetwork.mask, true), (UserNetwork.network, true),
        (UserNetwork.guest, false), (UserNetwork.network | 99, false),
    ]
    for (destination, expectedReply) in destinations {
        let network = UserNetwork(nameServer: "127.0.0.1")
        defer { network.stop() }
        var request = [UInt8](repeating: 0, count: 240)
        request.replaceSubrange(0..<3, with: [1, 1, 6])
        let datagram: [UInt8] = [0, 68, 0, 67, 0, 248, 0, 0] + request
        network.queue.sync {
            network.engine.udp(Fields(datagram), from: UserNetwork.guest, to: destination)
        }
        let reply = network.receive()
        #expect((reply != nil) == expectedReply)
        if expectedReply, let reply {
            #expect(reply[42] == 2)
            #expect(Array(reply[30..<34]) == [255, 255, 255, 255])
        }
    }
}
