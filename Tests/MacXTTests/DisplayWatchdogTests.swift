import EmulatorDisplay
import Testing
@testable import MacXT

@Test func displayWatchdogReportsAPictureThatStandsStillOnce() {
    var watchdog = DisplayWatchdog()
    #expect(watchdog.check(behind: false, inSight: true, now: 0) == nil)
    // A picture that waits for less than the patience is no report.
    #expect(watchdog.check(behind: true, inSight: true, now: 1) == nil)
    #expect(watchdog.check(behind: false, inSight: true, now: 2) == nil)
    for second in 10..<15 { #expect(watchdog.check(behind: true, inSight: true, now: Double(second)) == nil) }
    #expect(watchdog.check(behind: true, inSight: true, now: 15) == .frozen)
    for second in 16..<60 { #expect(watchdog.check(behind: true, inSight: true, now: Double(second)) == nil) }
    #expect(watchdog.check(behind: false, inSight: true, now: 60) == .recovered(after: 50))
    #expect(watchdog.check(behind: false, inSight: true, now: 61) == nil)
}

@Test func displayWatchdogTellsAWindowOutOfSightFromOneInSight() {
    var watchdog = DisplayWatchdog()
    // The display goes to sleep and nothing is drawn: a note, not a picture that stands still.
    for second in 0..<5 { #expect(watchdog.check(behind: true, inSight: false, now: Double(second)) == nil) }
    #expect(watchdog.check(behind: true, inSight: false, now: 5) == .unseen)
    #expect(watchdog.check(behind: true, inSight: false, now: 3600) == nil)
    // It wakes: the patience begins again, and then the picture does stand still.
    for second in 3601..<3606 { #expect(watchdog.check(behind: true, inSight: true, now: Double(second)) == nil) }
    #expect(watchdog.check(behind: true, inSight: true, now: 3606) == .frozen)
    #expect(watchdog.check(behind: false, inSight: true, now: 3610) == .recovered(after: 3610))
}

@Test func mainThreadPulseReportsAQuestionThatWaitsOnce() {
    var pulse = MainThreadPulse()
    #expect(pulse.tick(now: 0) == .ask)
    #expect(pulse.answered(now: 0.01) == nil)
    #expect(pulse.tick(now: 1) == .ask)
    #expect(pulse.tick(now: 2) == .wait)
    #expect(pulse.tick(now: 6) == .silent(5))
    #expect(pulse.tick(now: 7) == .wait)
    #expect(pulse.answered(now: 9) == 8)
    // A watching thread that was itself held up for long finds no question waiting.
    #expect(pulse.tick(now: 100) == .ask)
    #expect(pulse.answered(now: 100.01) == nil)
}

@Test func frameGateCountsWhatMetalReports() {
    let gate = FrameGate()
    gate.completed(gate.committed(now: 0))
    gate.completed(gate.committed(now: 1), error: "lost")
    let stages = gate.adding(to: DrawingStages(draws: 7, committed: 2))
    #expect(stages.draws == 7)
    #expect(stages.finished == 2)
    #expect(stages.errors == 1)
    #expect(stages.lastError == "lost")
    #expect(stages.givenUp == 0)
}
