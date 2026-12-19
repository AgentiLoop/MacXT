import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test func mouseStepsMatchExhaustiveSearch() {
    func reference(_ x: Int, _ y: Int) -> (dx: Int, dy: Int, factor: Int) {
        func size(_ dx: Int, _ dy: Int) -> Int { max(dx, dy) + min(dx, dy) / 2 }
        var best = (dx: 0, dy: 0, factor: 1)
        let far = (dx: min(63, abs(x) / 10), dy: min(63, abs(y) / 10))
        if size(far.dx, far.dy) >= 7 { best = (far.dx, far.dy, 10) }
        for (limit, factor) in [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)] {
            for dx in 0...min(limit, abs(x) / factor) {
                for dy in 0...min(limit, abs(y) / factor) where size(dx, dy) == limit
                    && (dx + dy) * factor > (best.dx + best.dy) * best.factor {
                    best = (dx, dy, factor)
                }
            }
        }
        return (best.dx * x.signum(), best.dy * y.signum(), best.factor)
    }
    let coordinates = Array(-100...100) + [-10000, -640, -630, -629, 629, 630, 640, 10000]
    for x in coordinates {
        for y in coordinates {
            let expected = reference(x, y)
            let actual = NeXTMachine.mouseStep(toward: x, y)
            #expect(actual.dx == expected.dx && actual.dy == expected.dy && actual.factor == expected.factor)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_MOUSE_BENCH"] == "1"))
func mouseStepBenchmark() {
    let start = ProcessInfo.processInfo.systemUptime
    var checksum = 0
    for index in 0..<1_000_000 {
        let step = NeXTMachine.mouseStep(toward: index % 401 - 200, index % 307 - 153)
        checksum &+= step.dx &* 31 &+ step.dy &* 7 &+ step.factor
    }
    print("MOUSE STEP: \(ProcessInfo.processInfo.systemUptime - start)s, checksum \(checksum)")
}
