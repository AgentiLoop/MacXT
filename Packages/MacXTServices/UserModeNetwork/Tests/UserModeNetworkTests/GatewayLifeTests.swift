import Foundation
import Testing
@testable import UserModeNetwork

private let hello = [UInt8](repeating: 0xFF, count: 6) + [2, 0, 0, 0, 0, 1] + [UInt8](repeating: 0, count: 48)

/// Letting go of the network while frames are on their way, or while its queue is at work, ends
/// it. (It used to wait for its own queue on that queue, which stops the program.)
@Test func aNetworkCanBeLetGoAtAnyMoment() async {
    for round in 0..<20_000 {
        let network = UserNetwork(nameServer: "127.0.0.1")
        network.transmit(hello)
        if round % 2 == 0 { network.stop() }
    }
    // The gateway goes too, once its queue has got to it.
    weak var engine: Gateway?
    do {
        let network = UserNetwork(nameServer: "127.0.0.1")
        engine = network.engine
        network.transmit(hello)
    }
    for _ in 0..<500 where engine != nil { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(engine == nil)
}

@Test func theClockGoesOnAfterFebruary2036() {
    // Unix time 0 is 2,208,988,800 seconds after 1900; the 32 bits run out 2,085,978,496 later.
    func stamp(_ seconds: UInt64, _ fraction: UInt64) -> UInt64 { seconds << 32 | fraction }
    #expect(Gateway.ntpTime(0) == stamp(2_208_988_800, 0))
    #expect(Gateway.ntpTime(1.5) == stamp(2_208_988_801, 0x8000_0000))
    #expect(Gateway.ntpTime(2_085_978_495) == stamp(0xFFFF_FFFF, 0))
    #expect(Gateway.ntpTime(2_085_978_496.25) == stamp(0, 0x4000_0000))
}

/// The route is announced to a guest at its first frame, and again right after a BOOTP answer.
@Test func theRouteIsAnnouncedWhenItIsDue() async throws {
    let network = UserNetwork(nameServer: "127.0.0.1")
    defer { network.stop() }
    func announcements(within milliseconds: Int) async throws -> Int {
        var count = 0
        for _ in 0..<milliseconds / 5 {
            while let frame = network.receive() { if frame[23] == 17, frame[34] == 2, frame[35] == 8 { count += 1 } }
            try await Task.sleep(for: .milliseconds(5))
        }
        return count
    }
    network.transmit(hello)
    #expect(try await announcements(within: 300) == 1)
    network.queue.sync { network.engine.announceRouteSoon() }
    #expect(try await announcements(within: 300) == 1)
    #expect(try await announcements(within: 300) == 0)
}
