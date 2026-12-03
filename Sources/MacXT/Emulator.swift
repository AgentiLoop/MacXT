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
    func latest() -> Snapshot { lock.withLock { snapshot } }
    func stop() { lock.withLock { stopped = true } }
    func reset() { lock.withLock { resetRequested = true } }
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }
    /// When set, the guest runs no faster than a 25 MHz machine; otherwise as fast as it can.
    var limitsSpeed: Bool {
        get { lock.withLock { realTime } }
        set { lock.withLock { realTime = newValue } }
    }

    private func run() {
        var failure: String?
        var published = DispatchTime.now().uptimeNanoseconds
        var hostStart = published
        var guestStart = machine.instructions
        while true {
            lock.lock()
            if stopped { lock.unlock(); return }
            let pending = inputs
            inputs.removeAll(keepingCapacity: true)
            let reset = resetRequested
            resetRequested = false
            let idle = paused
            let limited = realTime
            lock.unlock()

            if reset {
                do { try machine.reset(); failure = nil } catch { failure = String(describing: error) }
            }
            if idle || failure != nil {
                publish(failure)
                Thread.sleep(forTimeInterval: 0.02)
                hostStart = DispatchTime.now().uptimeNanoseconds
                guestStart = machine.instructions
                continue
            }
            for input in pending {
                switch input {
                case .key(let code, let modifiers, let down): machine.key(code, modifiers: modifiers, down: down)
                case .move(let dx, let dy): machine.mouseMove(dx: dx, dy: dy)
                case .button(let left, let down): machine.mouseButton(left: left, down: down)
                }
            }
            let before = machine.instructions
            do { try machine.run(instructions: 20_000) } catch { failure = String(describing: error) }
            if failure == nil && machine.instructions == before { failure = "CPU stopped" }

            let now = DispatchTime.now().uptimeNanoseconds
            if now - published >= 16_000_000 || failure != nil {
                published = now
                publish(failure)
            }
            if limited {
                // 4 clocks per instruction at 25 MHz: 160 ns of guest time each.
                let guest = UInt64(machine.instructions - guestStart) * 160
                if guest > now - hostStart { Thread.sleep(forTimeInterval: Double(guest - (now - hostStart)) / 1e9) }
            } else {
                hostStart = now
                guestStart = machine.instructions
            }
        }
    }

    private func publish(_ failure: String?) {
        let next = Snapshot(video: machine.bus.video, instructions: machine.instructions,
                            programCounter: machine.cpu.programCounter, failure: failure)
        lock.withLock { snapshot = next }
    }
}
