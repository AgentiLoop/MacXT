import Testing
@testable import MacXTCore

@Test func restartingGuestPaceDiscardsPauseAndResetTimingDebt() {
    var pace = GuestPace()
    pace.restart(at: 10)
    pace.frameSent()
    pace.frameArrived()
    pace.called()
    pace.showed()
    pace.showed()
    pace.passed(0.02, rest: 0, from: 10, to: 10.001, .exact)
    #expect(pace.isWaiting)
    #expect(pace.wakesFrom == nil)

    pace.restart(at: 100)
    #expect(pace.due == 100)
    #expect(!pace.isWaiting)
    #expect(!pace.sleeps(at: 100))
    #expect(pace.wakesFrom == 100 - GuestPace.longestLead)

    pace.passed(0.005, rest: 0.005, from: 100, to: 100, .free)
    #expect(!pace.sleeps(at: 100))
}

@Test func pausedRequestsRetainReleaseButConsumeResetOnlyOnce() {
    var requests = Emulator.Requests()
    requests.paused = true
    requests.reset = true
    requests.isCalling = true
    requests.add(.key(0x39, modifiers: 0, down: false))
    requests.add(.key(0x3A, modifiers: 0, down: true))
    let reset = requests.take()
    #expect(reset.reset && reset.paused && reset.inputs.isEmpty)
    let stillPaused = requests.take()
    #expect(!stillPaused.reset && !stillPaused.isCalling && stillPaused.inputs.isEmpty)
    requests.paused = false
    let resumed = requests.take()
    #expect(resumed.inputs == [.key(0x39, modifiers: 0, down: false)])
    #expect(requests.take().inputs.isEmpty)
}
