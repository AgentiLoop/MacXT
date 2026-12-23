import AppKit
import Testing
@testable import EmulatorDisplay
@testable import MacXTCore

/// What the window costs with NeXTSTEP idle, drawing at every refresh of the display and resting. Opt-in, nothing is seen
/// of it: MACXT_IDLE_HD (cloned) and MACXT_IDLE_ROM; -c release.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_IDLE_HD"] != nil))
func whatAStillPictureCosts() async throws {
    let environment = ProcessInfo.processInfo.environment
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("idle-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: environment["MACXT_IDLE_HD"]!), to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let session = EmulatorSession(arguments: ["MacXT"])
    (session.cdDrive, session.compiledCode, session.romURL, session.hardDiskURL) = (false, true, URL(fileURLWithPath: environment["MACXT_IDLE_ROM"]!), disk)
    let unseen = try #require(UnseenSession(session)), renderer = try #require(session.renderer)
    defer { unseen.end() }
    unseen.drawAsInTheApp()
    session.start()
    try await Task.sleep(for: .seconds(60))

    func usage() -> (cpu: Double, wakes: Double) {
        var info = rusage_info_v6(), base = mach_timebase_info()
        withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) } }
        mach_timebase_info(&base)
        return (Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9, Double(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups))
    }
    func measure(_ name: String, _ body: () async throws -> Void) async throws -> Double {
        let before = usage(), stages = renderer.stages, start = ProcessInfo.processInfo.systemUptime
        try await body()
        let after = usage(), later = renderer.stages, seconds = ProcessInfo.processInfo.systemUptime - start
        print(String(format: "IDLE %@: %.0f wakeups/s, CPU %.2f %%, %.0f looks/s, %.1f frames/s", name, (after.wakes - before.wakes) / seconds, (after.cpu - before.cpu) / seconds * 100,
                     Double(later.draws - stages.draws) / seconds, Double(later.committed - stages.committed) / seconds))
        return (after.wakes - before.wakes) / seconds
    }
    func move() async throws {
        for step in 0..<500 { session.emulator?.send(.move(dx: step % 40 < 20 ? 3 : -3, dy: 0)); try await Task.sleep(for: .milliseconds(8)) }
    }
    var wakes: [Double] = []
    for rests in [false, true, false, true] {
        renderer.restingView = rests ? unseen.view : nil
        renderer.wake()
        try await Task.sleep(for: .seconds(2))
        let name = rests ? "resting" : "always drawing"
        wakes.append(try await measure(name + ", still", { try await Task.sleep(for: .seconds(10)) }))
        _ = try await measure(name + ", pointer moving", move)
        // From a movement to its frame, after a rest.
        var waits: [Double] = []
        for turn in 0..<30 {
            try await Task.sleep(for: .milliseconds(500))
            let count = renderer.stages.committed, start = ProcessInfo.processInfo.systemUptime
            session.emulator?.send(.move(dx: turn % 2 == 0 ? 8 : -8, dy: 0))
            while renderer.stages.committed == count, ProcessInfo.processInfo.systemUptime - start < 1 { await Task.yield() }
            waits.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        waits.sort()
        print(String(format: "IDLE %@: movement to frame %.1f ms, at worst %.1f", name, waits[15], waits[29]))
        #expect(waits[29] < 100)
    }
    #expect(max(wakes[1], wakes[3]) < min(wakes[0], wakes[2]))
}
