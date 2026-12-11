import Testing
import UserModeNetwork

@Test func arpThroughPublicFrameInterface() throws {
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    let mac: [UInt8] = [2, 0, 0, 0, 0, 1]
    let guest: [UInt8] = [10, 0, 2, 15]
    let gateway: [UInt8] = [10, 0, 2, 2]
    let request = [UInt8](repeating: 255, count: 6) + mac + [8, 6]
        + [0, 1, 8, 0, 6, 4, 0, 1] + mac + guest + [UInt8](repeating: 0, count: 6) + gateway
    network.transmit(request)
    network.settle()
    var reply: [UInt8]?
    while let frame = network.receive() {
        if frame[12...13].elementsEqual([8, 6]) { reply = frame; break }
    }
    let frame = try #require(reply)
    #expect(frame[20...21].elementsEqual([0, 2]))
    #expect(frame[28...31].elementsEqual(gateway))
    #expect(frame[32...37].elementsEqual(mac))
    #expect(frame[38...41].elementsEqual(guest))
    #expect(network.counts.sent == 1)
}
