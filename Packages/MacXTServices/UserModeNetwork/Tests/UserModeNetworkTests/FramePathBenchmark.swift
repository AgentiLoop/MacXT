import Foundation
import Testing
@testable import UserModeNetwork

/// Frames per second through emitIP and receive with full-size TCP payloads.
/// Runs only with NET_BENCHMARK=1.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NET_BENCHMARK"] == "1"))
func framePathBenchmark() {
    let network = UserNetwork()
    defer { network.stop() }
    let payload = [UInt8](repeating: 0x5A, count: 1460)
    let frames = 300_000
    var bytes = 0
    let start = Date()
    for _ in 0..<frames {
        network.queue.sync { network.engine.emitIP(6, from: UserNetwork.gateway, payload) }
        bytes += network.receive()?.count ?? 0
    }
    let seconds = Date().timeIntervalSince(start)
    print("Frame path: \(Int(Double(frames) / seconds / 1000)) k frames/s, \(Int(Double(bytes) / seconds / 1_000_000)) MB/s")
}
