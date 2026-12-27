import Foundation
import Network
import os
import Testing
@testable import UserModeNetwork

@Test func resolverSelectsFirstIPv4ServerLikePre2() {
    #expect(UserNetwork.nameServer(in: "# nameserver 127.0.0.9\nnameserver ::1\n nameserver\t127.0.0.2 # local\nnameserver 127.0.0.3") == "127.0.0.2")
    #expect(UserNetwork.nameServer(in: "nameserver 999.1.1.1\nnameserver 1..2.3.4\nnameserver 1.2.3.4.5\nnameserver invalid\nnameserver 127.0.0.4") == "127.0.0.4")
    #expect(UserNetwork.nameServer(in: "nameserver ::1\nsearch example.test") == nil)
    #expect(UserNetwork.nameServer(in: "") == nil)
}

private func resolverRequest(_ gateway: Gateway) {
    // Empty DNS payload is forwarded, rather than answered by the local-name service.
    gateway.udp(Fields([0xC0, 0x00, 0, 53, 0, 8, 0, 0]),
                from: UserNetwork.guest, to: UserNetwork.nameServer)
}

@Test func automaticResolverReplacesChangedRoutesLikePre2() throws {
    let server = OSAllocatedUnfairLock(initialState: Optional("127.0.0.2"))
    let queue = DispatchQueue(label: "resolver refresh test")
    let gateway = Gateway(queue: queue, line: FrameLine(), gatewayHost: "127.0.0.1",
                          hostNameServer: nil, systemNameServer: { server.withLock { $0 } })
    try queue.sync {
        defer { gateway.stop() }
        let key = Gateway.FlowKey(guestPort: 49152, address: UserNetwork.nameServer, port: 53)
        resolverRequest(gateway)
        let first = try #require(gateway.datagrams[key])
        #expect(first.connection.endpoint == .hostPort(host: "127.0.0.2", port: 53))
        resolverRequest(gateway)
        #expect(gateway.datagrams[key] === first)
        server.withLock { $0 = "127.0.0.3" }
        resolverRequest(gateway)
        let second = try #require(gateway.datagrams[key])
        #expect(second !== first)
        #expect(second.connection.endpoint == .hostPort(host: "127.0.0.3", port: 53))
        server.withLock { $0 = nil }
        #expect(gateway.host(for: UserNetwork.nameServer) == nil)
        resolverRequest(gateway)
        #expect(gateway.datagrams[key] === second)
        server.withLock { $0 = "127.0.0.4" }
        resolverRequest(gateway)
        #expect(gateway.datagrams[key] !== second)
        #expect(gateway.datagrams[key]?.connection.endpoint == .hostPort(host: "127.0.0.4", port: 53))
        #expect(gateway.datagrams.count == 1)
    }
}

@Test func explicitResolverOverridesHostChangesAndMissingResolverDoesNotFallback() throws {
    let reads = OSAllocatedUnfairLock(initialState: 0)
    let queue = DispatchQueue(label: "resolver override test")
    let gateway = Gateway(queue: queue, line: FrameLine(), gatewayHost: "127.0.0.1",
                          hostNameServer: "127.0.0.5", systemNameServer: {
        reads.withLock { $0 += 1 }
        return nil
    })
    let automatic = Gateway(queue: queue, line: FrameLine(), gatewayHost: "127.0.0.1",
                            hostNameServer: nil, systemNameServer: { nil })
    try queue.sync {
        defer { gateway.stop(); automatic.stop() }
        resolverRequest(gateway)
        let first = try #require(gateway.datagrams.values.first)
        resolverRequest(gateway)
        #expect(gateway.datagrams.values.first === first)
        #expect(first.connection.endpoint == .hostPort(host: "127.0.0.5", port: 53))
        #expect(reads.withLock { $0 } == 0)
        resolverRequest(automatic)
        #expect(automatic.datagrams.isEmpty)
    }
}