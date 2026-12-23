import Foundation
import MB8795Ethernet
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// Runs a pace against a clock of its own. A slice is a guest millisecond.
private struct Run {
    var pace = GuestPace(), now = 100.0, guest = 0.0, sleeps = 0
    /// How late each sleep ends.
    var oversleep = 0.0
    init() { pace.restart(at: now) }

    /// `work`: the part of each slice that is not rest; `speed`: how many times faster than the guest the Mac works.
    mutating func go(_ seconds: Double, work: Double, speed: Double, _ way: GuestPace.Way = .free) {
        let end = now + seconds
        while now < end {
            let start = now
            now += 0.001 * work / speed
            guest += 0.001
            pace.passed(0.001, rest: 0.001 * (1 - work), from: start, to: now, way)
            if pace.sleeps(at: now) {
                now = max(now, pace.due) + oversleep
                sleeps += 1
            }
        }
    }
}

@Test(arguments: [0, 0.002, 0.01]) func aRestingGuestKeepsTheMacsTimeAndSeldomWakesIt(oversleep: Double) {
    var run = Run()
    run.oversleep = oversleep
    run.go(20, work: 0.02, speed: 10)
    #expect(abs(run.guest / 20 - 1) < 0.005)
    #expect(run.sleeps < 20 * 90)
}

@Test func aBusyGuestIsNotHeldUpAndGivesTheTimeBackAtRest() {
    var run = Run()
    run.go(0.1, work: 1, speed: 6)
    #expect(run.sleeps == 0 && abs(run.guest - 0.6) < 0.01)
    run.go(10, work: 0, speed: 6)
    #expect(abs(run.guest - 10.1) < 0.05)
    // No more than a second is owed, whatever it did.
    run.go(5, work: 1, speed: 6)
    let guest = run.guest
    run.go(20, work: 0, speed: 6)
    #expect(abs(run.guest - guest - 19) < 0.05)
}

@Test func aSlowMacsWorkIsNotMistakenForRest() {
    var run = Run()
    run.go(10, work: 0.5, speed: 1)
    #expect(abs(run.guest - 10) < 0.05)
}

@Test func withSoundWorkTakesItsTimeToo() {
    var run = Run()
    run.go(2, work: 1, speed: 6, .exact)
    #expect(abs(run.guest - 2) < 0.01)
    #expect(run.pace.wakesFrom == nil)
    // What the Mac did not manage in 30 ms is not made up.
    run.now += 1
    let guest = run.guest
    run.go(1, work: 1, speed: 6, .exact)
    #expect(abs(run.guest - guest - 1.03) < 0.01)
}

@Test func waitingForTheDiskIsNotSlept() {
    var run = Run()
    run.go(0.01, work: 0.05, speed: 6, .disk)
    #expect(run.sleeps == 0 && run.guest > 0.5)
}

@Test func aCallLetsTheGuestGoOnToItsAnswerButNotForGood() {
    var pace = GuestPace()
    pace.restart(at: 0)
    var guest = 0.0
    func sleepsNext() -> Bool { guest += 0.001; pace.passed(0.001, rest: 0.001, from: 0, to: 0, .free); return pace.sleeps(at: 0) }
    while !sleepsNext() {}
    #expect(abs(guest - GuestPace.stillLead) < 0.002)
    // The Mac's time stands still here: the guest is as far ahead as it gets.
    pace.called()
    #expect(!pace.sleeps(at: 0))
    let before = guest
    while !sleepsNext() {}
    #expect(guest - before >= 1.0 / 68 && guest <= GuestPace.longestLead + 0.002)
    // Called again and again, it still does not run away.
    for _ in 0..<100 { pace.called(); if !pace.sleeps(at: 0) { _ = sleepsNext() } }
    #expect(guest <= GuestPace.longestLead + 0.003)
}

@Test func whileItWaitsForTheNetworkTheGuestIsNotLetAhead() {
    var pace = GuestPace()
    pace.restart(at: 0)
    pace.passed(0.00025, rest: 0.00025, from: 0, to: 0, .free)
    #expect(!pace.sleeps(at: 0) && !pace.isWaiting)
    pace.frameSent()
    pace.passed(0.00025, rest: 0.00025, from: 0, to: 0, .free)
    #expect(pace.isWaiting && pace.sleeps(at: 0))
    // The answer is seen to at once, and then it waits as before.
    pace.frameArrived()
    #expect(!pace.sleeps(at: 0))
    for _ in 0..<8 { pace.passed(0.00025, rest: 0.00025, from: 0, to: 0, .free) }
    #expect(pace.sleeps(at: 0))
    // It does not wait for ever.
    pace.passed(GuestPace.patience, rest: 0, from: 0, to: 1, .free)
    #expect(!pace.isWaiting)
}

@Test func whileThePictureMovesNoFrameIsPassedOver() {
    var pace = GuestPace()
    pace.restart(at: 0)
    for _ in 0..<2 { pace.passed(0.004, rest: 0, from: 0, to: 0.004, .free); pace.showed() }
    pace.restart(at: 0)
    #expect(!pace.sleeps(at: 0))
    var moving = GuestPace()
    moving.restart(at: 0)
    moving.passed(0.005, rest: 0.005, from: 0, to: 0, .free)
    #expect(!moving.sleeps(at: 0))
    // One picture alone, as when a clock's minute passes, is no movement.
    moving.showed()
    #expect(!moving.sleeps(at: 0))
    moving.showed()
    #expect(moving.sleeps(at: 0))
}

@Test func whatIsAskedOfAPausedMachine() {
    var requests = Emulator.Requests()
    requests.add(.key(0x39, modifiers: 0, down: true))
    let first = requests.take()
    #expect(first.inputs.count == 1 && requests.inputs.isEmpty)
    requests.paused = true
    requests.isCalling = true
    requests.add(.key(0x39, modifiers: 0, down: false))
    requests.add(.key(0x3A, modifiers: 0, down: true))
    requests.add(.button(left: true, down: true))
    requests.add(.move(dx: 3, dy: 1))
    requests.add(.move(dx: 4, dy: -2))
    requests.add(.button(left: true, down: false))
    let asked = requests.take()
    #expect(asked.inputs.isEmpty && asked.isCalling && !requests.isCalling)
    requests.paused = false
    // The key let go of is not lost: it would stay down in the guest.
    let later = requests.take()
    #expect(later.inputs == [.key(0x39, modifiers: 0, down: false), .move(dx: 7, dy: -1), .button(left: true, down: false)])
}

private func looping() throws -> NeXTMachine {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x60, 0xFE])
    return try NeXTMachine(rom: rom, model: .m68040)
}

/// A network with nothing but its line.
private final class Wire: NetworkAttachment {
    let line = FrameLine()
    func transmit(_ frame: [UInt8]) {}
    func receive() -> [UInt8]? { line.take() }
    func whenFramesArrive(_ call: @escaping @Sendable () -> Void) { line.whenFramesArrive(call) }
}

@Test func aPausedMachineSleepsUntilItIsCalled() throws {
    let machine = try looping(), wire = Wire()
    machine.network = wire
    let emulator = Emulator(machine: machine)
    emulator.start()
    defer { emulator.stop() }
    func wait(_ what: () -> Bool) -> Bool {
        for _ in 0..<4_000 { if what() { return true }; usleep(5_000) }
        return false
    }
    /// The number of turns once it stands still.
    func settled() -> Int {
        var last = -1
        for _ in 0..<50 where emulator.turnsTaken != last { last = emulator.turnsTaken; usleep(100_000) }
        return last
    }
    #expect(wait { emulator.latest().instructions > 0 })
    emulator.isPaused = true
    let turns = settled(), position = emulator.latest().instructions
    usleep(300_000)
    #expect(emulator.turnsTaken == turns)
    // A frame wakes it, once for as many as lie there, and the machine stays where it is.
    wire.line.append([1])
    wire.line.append([2])
    #expect(settled() == turns + 1)
    #expect(emulator.latest().instructions == position)
    emulator.isPaused = false
    #expect(wait { emulator.latest().instructions > position })
}

@Test func drawingIsShownWhenItIsFinishedOrTakesTooLong() {
    var watch = DrawingWatch(writes: 0, patience: 100_000, interval: 20_000)
    func ran(_ from: Int, _ to: Int, _ writes: Int) -> Bool { watch.ran(from: from, to: to, writes: writes) }
    func overdue(_ now: Int) -> Bool { watch.isOverdue(at: now) }
    let still = ran(0, 1_000, 0), idle = watch.isDrawing
    #expect(!still && !idle)
    let starts = ran(1_000, 2_000, 5), draws = watch.isDrawing
    #expect(!starts && draws)
    let early = ran(2_000, 11_000, 5), finished = ran(11_000, 12_000, 5), after = watch.isDrawing
    #expect(!early && finished && !after)
    // One that never ends: late the first time, then often, until it does end.
    var now = 20_000, writes = 5, shown: [Int] = []
    while now < 200_000 {
        if overdue(now) { shown.append(now) }
        writes += 1
        _ = ran(now, now + 1_000, writes)
        now += 1_000
    }
    #expect(shown == [120_000, 140_000, 160_000, 180_000])
    let ends = ran(now, now + 10_000, writes)
    #expect(ends)
    _ = ran(300_000, 301_000, writes + 1)
    let soon = overdue(390_000), late = overdue(400_000)
    #expect(!soon && late)
}
