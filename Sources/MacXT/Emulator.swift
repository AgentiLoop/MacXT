import Foundation

/// Runs one machine on its own thread for the window app. The window sends input and
/// reads back the latest picture; nothing else touches the machine once `start` is called.
final class Emulator: @unchecked Sendable {
    enum Input: Sendable {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case move(dx: Int, dy: Int)
        case button(left: Bool, down: Bool)
    }

    struct Snapshot: Sendable {
        var video: [UInt8]
        /// Counts the pictures published: it changes only when `video` does.
        var frame = 0
        var instructions = 0
        var programCounter: UInt32 = 0
        var failure: String?
    }

    private let machine: NeXTMachine
    private let lock = NSLock()
    private var inputs: [Input] = []
    private var snapshot: Snapshot
    private var paused = false
    private var stopped = false
    private var realTime = false
    private var resetRequested = false
    private var pictureDue = 0.0

    // 4 clocks per instruction at 25 MHz: 6.25 million instructions a second.
    private static let rate = Double(NeXTBus.clocksPerMicrosecond) * 1e6 / Double(NeXTBus.clocksPerInstruction)
    // One millisecond of guest time: the unit the thread runs or sleeps in.
    private static let slice = NeXTBus.instructions(forMicroseconds: 1000)

    init(machine: NeXTMachine) {
        self.machine = machine
        snapshot = Snapshot(video: machine.bus.video, programCounter: machine.cpu.programCounter)
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "MacXT emulation"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func send(_ input: Input) { lock.withLock { inputs.append(input) } }
    /// The newest snapshot. The next one is taken at host time `due` (system uptime), by
    /// default as soon as possible: the window asks for it shortly before each display
    /// refresh, so every refresh shows the guest's screen as it was a few milliseconds ago.
    func latest(nextBy due: Double = 0) -> Snapshot {
        lock.withLock {
            pictureDue = due
            return snapshot
        }
    }
    func stop() { lock.withLock { stopped = true } }
    func reset() { lock.withLock { resetRequested = true } }
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }
    /// When set, the guest runs no faster than a 25 MHz machine. Otherwise it runs as fast
    /// as it can while it has work to do, and its time passes at the real rate while it waits.
    var limitsSpeed: Bool {
        get { lock.withLock { realTime } }
        set { lock.withLock { realTime = newValue } }
    }

    /// Runs the machine in slices. At real speed a slice runs only once the host clock has
    /// reached it and the thread sleeps until then, so it does not spin. The guest's idle
    /// loop is passed over, not executed (`NeXTMachine.run`), so a waiting guest costs
    /// little either way. A snapshot is published when `latest` asked for one.
    private func run() {
        var failure: String?
        var hostOrigin = ProcessInfo.processInfo.systemUptime
        var guestOrigin = machine.instructions
        var wasUnpaced = false
        var idleUntil = 0.0
        while true {
            lock.lock()
            if stopped { lock.unlock(); return }
            let pending = inputs
            inputs.removeAll(keepingCapacity: true)
            let reset = resetRequested
            resetRequested = false
            let idle = paused
            let limited = realTime
            let due = pictureDue
            lock.unlock()

            if reset {
                do { try machine.reset(); failure = nil } catch { failure = String(describing: error) }
            }
            if idle || failure != nil {
                publish(failure, due: due)
                Thread.sleep(forTimeInterval: 0.02)
                hostOrigin = ProcessInfo.processInfo.systemUptime
                guestOrigin = machine.instructions
                continue
            }
            for input in pending {
                switch input {
                case .key(let code, let modifiers, let down): machine.key(code, modifiers: modifiers, down: down)
                case .move(let dx, let dy): machine.mouseMove(dx: dx, dy: dy)
                case .button(let left, let down): machine.mouseButton(left: left, down: down)
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now >= due { publish(nil, due: due) }
            let position = machine.instructions
            if reset || !limited || wasUnpaced {
                // Unpaced, or the count went back to zero: the pacing clock starts here.
                hostOrigin = now
                guestOrigin = position
                wasUnpaced = !limited
            }
            var target = guestOrigin + Int(max(0, now - hostOrigin) * Self.rate)
            // Do not run unbounded catch-up work after the host or the thread was held up.
            let ahead = Int(Self.rate * 0.03)
            if target > position + ahead {
                target = position + ahead
                guestOrigin = target
                hostOrigin = now
            }
            // Whole slices only.
            let count = Self.slice
            if limited && position + count > target {
                Thread.sleep(forTimeInterval: min(0.002, Double(position + count - target) / Self.rate))
                continue
            }
            let idleBefore = machine.idleInstructions
            do { try machine.run(instructions: count, skippingIdle: true) } catch { failure = String(describing: error) }
            if failure == nil && machine.instructions == position { failure = "CPU stopped" }
            if !limited {
                // Unpaced, the time the guest spent waiting still passes at its real rate.
                // A sleep that ran late is made up for, by a few milliseconds at most.
                idleUntil = max(idleUntil, now - 0.005) + Double(machine.idleInstructions - idleBefore) / Self.rate
                let wait = idleUntil - ProcessInfo.processInfo.systemUptime
                if wait > 0.001 { Thread.sleep(forTimeInterval: wait) }
            }
        }
    }

    /// The video memory last published; touched only by the emulation thread.
    private var published: [UInt8] = []

    private var publishedWrites = -1

    /// `due` is the request this answers; one that arrived since stays pending.
    private func publish(_ failure: String?, due: Double) {
        let video = machine.bus.video
        // Video memory nobody wrote to since the last picture has not changed; written
        // memory is compared, as much of what is drawn is the same pixels again.
        let writes = machine.bus.videoWrites
        let changed = writes != publishedWrites && video.withUnsafeBytes { new in
            published.withUnsafeBytes { old in
                old.count != new.count || memcmp(old.baseAddress, new.baseAddress, new.count) != 0
            }
        }
        publishedWrites = writes
        if changed { published = video }
        let instructions = machine.instructions, programCounter = machine.cpu.programCounter
        lock.withLock {
            if pictureDue == due { pictureDue = .infinity }
            if changed {
                snapshot.video = video
                snapshot.frame += 1
            }
            snapshot.instructions = instructions
            snapshot.programCounter = programCounter
            snapshot.failure = failure
        }
    }
}
