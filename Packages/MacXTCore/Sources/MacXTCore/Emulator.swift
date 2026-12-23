// The emulation thread, written from CLEANROOM_SPEC.md (Part 5): it runs the machine a guest
// millisecond at a time, takes input and media changes from other threads, and publishes what the
// app may know of the machine. GuestPace.swift says when it sleeps and PictureWatch.swift when there
// is a picture to publish.

import EmulatorAudio
import EmulatorMedia
import Foundation
import MacXTMachine

final class Emulator: @unchecked Sendable {
    typealias StartupPicture = MacXTCore.StartupPicture

    enum Input: Sendable, Equatable {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case move(dx: Int, dy: Int)
        /// A move delivered in full, apart from motion before and after it.
        case moveAlone(dx: Int, dy: Int)
        case button(left: Bool, down: Bool)
        case powerKey

        /// Not meant for a machine that is paused. All else counts when it goes on: a key let go of
        /// meanwhile would otherwise stay down in the guest.
        fileprivate var isPress: Bool {
            switch self {
            case let .key(code, _, down): down && code != 0     // 0: only the modifiers changed
            case let .button(_, down): down
            default: false
            }
        }
    }

    /// What the rest of the app may know of the machine, copied out under the lock.
    struct Snapshot: Sendable {
        /// The shown part of the CPU board's video memory as last published.
        var video: [UInt8]
        /// The shown part of the NeXTdimension board's video memory, if there is a board.
        var dimension: [UInt8]?
        var dimensionEnabled = false
        /// Whether the board's picture was published after the CPU board's.
        var dimensionIsLatest = false
        /// Moves on only when a picture changes.
        var frame = 0
        var instructions = 0
        var programCounter: UInt32 = 0
        var failure: String?
        var shuttingDown = false
        /// A system runs, not the ROM: it has its disks in use, and hears the Power key.
        var kernelRunning = false
        /// How many times the guest has ejected the medium of each drive.
        var ejections: [NeXTMachine.Drive: Int] = [:]
        /// The clock chip's RAM (NVRAM) as last published, to keep in a file (NVStore).
        var clockRAM: [UInt8] = []
    }

    /// What other threads have asked for since the emulation thread last looked.
    struct Requests {
        var inputs: [Input] = []
        var media: [(drive: NeXTMachine.Drive, medium: Media?)] = []
        var reset = false
        var stopped = false
        /// Not taken, but kept as it was last set.
        var paused = false
        /// Any of these, or a frame from the network, since the thread last looked: a reason to wake it.
        var isCalling = false
        /// The network has a frame.
        var hasFrame = false

        mutating func add(_ input: Input) {
            if paused {
                if input.isPress { return }
                // Nobody takes them meanwhile: movement is added up.
                if case let .move(dx, dy) = input, case let .move(x, y)? = inputs.last {
                    inputs[inputs.count - 1] = .move(dx: x + dx, dy: y + dy)
                    return
                }
            }
            inputs.append(input)
        }

        /// While it is paused, input stays where it is until it goes on.
        mutating func take() -> Requests {
            var asked = self
            if paused { asked.inputs = [] } else { inputs = [] }
            (media, reset, isCalling, hasFrame) = ([], false, false, false)
            return asked
        }
    }

    /// Held for `requests` and `snapshot`, and signalled when the thread is called.
    private let gate = NSCondition()
    private var requests = Requests()
    private var snapshot: Snapshot
    /// How often the thread has gone round its loop.
    private var turns = 0

    /// Touched only by the emulation thread once it has started, as is all below.
    private let machine: NeXTMachine
    private let hidesStartupPicture: Bool
    private var startupPicture: StartupPicture
    private var video: ShownPicture
    private var board: ShownPicture?
    private var boardEnabled = false
    private var failure: String?
    private var pace = GuestPace()

    /// Guest instructions in a second, and in a millisecond.
    private let rate: Double
    private let slice: Int

    /// Guest seconds a continuous drawer may keep its first picture back, and the interval
    /// at which its later ones are shown. Set before `start`.
    var longestDrawing = 1.0
    var drawingInterval = 0.1

    /// Called on the emulation thread when there is a new picture, or something else that is not to wait:
    /// sound begins, a medium is ejected, the machine halts or shuts down. Set before `start`.
    var onNews: (@Sendable () -> Void)?
    private var soundRan = false

    /// The machine's sound output ends up here.
    let sound = SoundBuffer()

    init(machine: NeXTMachine, hideStartupVideo: Bool = false) {
        self.machine = machine
        rate = Double(machine.instructionsPerSecond)
        slice = machine.instructionsPerSecond / 1_000
        machine.soundSink = sound

        let slot = machine.dimension?.board
        hidesStartupPicture = hideStartupVideo && slot == nil
        startupPicture = StartupPicture(waitingForKernel: hidesStartupPicture)
        let count = machine.pictureBytes
        video = ShownPicture(count: count, bytes: hidesStartupPicture ? Self.black(machine) : Array(machine.video.prefix(count)), writes: machine.videoWrites)
        board = slot.map {
            let count = $0.rowPixels * $0.screen.height * 4
            return ShownPicture(count: count, bytes: [UInt8](repeating: 0, count: count), writes: 0)
        }
        snapshot = Snapshot(video: video.bytes, dimension: board?.bytes, programCounter: machine.programCounter)
    }

    private static func black(_ machine: NeXTMachine) -> [UInt8] { [UInt8](repeating: machine.color ? 0 : 0xFF, count: machine.pictureBytes) }

    // MARK: - From any thread

    func start() {
        machine.network?.whenFramesArrive { [weak self] in self?.call { $0.hasFrame = true } }
        let thread = Thread { [self] in run() }
        thread.name = "MacXT emulation"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func call(_ change: (inout Requests) -> Void) {
        gate.withLock {
            change(&requests)
            requests.isCalling = true
            gate.signal()
        }
    }

    func send(_ input: Input) { call { $0.add(input) } }

    /// nil ejects.
    func insert(_ media: Media?, in drive: NeXTMachine.Drive) { call { $0.media.append((drive, media)) } }
    func stop() { call { $0.stopped = true } }
    func reset() { call { $0.reset = true } }

    var isPaused: Bool {
        get { gate.withLock { requests.paused } }
        set { call { $0.paused = newValue } }
    }

    func latest() -> Snapshot { gate.withLock { snapshot } }
    var turnsTaken: Int { gate.withLock { turns } }

    // MARK: - The emulation thread

    private static var hostTime: Double { ProcessInfo.processInfo.systemUptime }

    private func holdsMedium(_ drive: NeXTMachine.Drive) -> Bool { machine.hasMedia(in: drive) == true }

    private var pictureWrites: Int { machine.videoWrites + (machine.dimension?.board.vramWrites ?? 0) }

    /// Waits until it is called or the time has come; nil: until it is called.
    private func sleep(until time: Double?, called from: Double? = nil) {
        gate.withLock {
            // A call that comes too early is not forgotten, but the thread sleeps on.
            while true {
                let now = Self.hostTime
                if let time, now >= time { return }
                let mayWake = time == nil || from != nil
                if mayWake, requests.isCalling || requests.stopped, now >= from ?? 0 { return }
                let next = mayWake && requests.isCalling ? min(time ?? .infinity, from ?? .infinity) : time
                if let next { gate.wait(until: Date(timeIntervalSinceNow: next - now)) } else { gate.wait() }
            }
        }
    }

    private func run() {
        var drawing = DrawingWatch(writes: pictureWrites, patience: Int(longestDrawing * rate), interval: Int(drawingInterval * rate))
        var statusDue = 0.0
        var loaded = Dictionary(uniqueKeysWithValues: NeXTMachine.Drive.allCases.map { ($0, holdsMedium($0)) })
        pace.restart(at: Self.hostTime)

        while true {
            let asked = gate.withLock {
                turns += 1
                return requests.take()
            }
            if asked.stopped { return }
            for change in asked.media {
                try? machine.insert(change.medium, in: change.drive)
                loaded[change.drive] = holdsMedium(change.drive)
            }
            if asked.reset {
                resetMachine()
                drawing.restart()
            }
            if asked.paused || failure != nil {
                publish(picture: true)
                drawing.wasShown()
                sleep(until: nil)
                pace.restart(at: Self.hostTime)
                continue
            }
            asked.inputs.forEach(deliver)
            if asked.hasFrame { pace.frameArrived() }
            if !asked.inputs.isEmpty || !asked.media.isEmpty || asked.reset { pace.called() }

            let start = Self.hostTime
            if drawing.isOverdue(at: machine.instructions) {
                publish(picture: true)
            } else if start >= statusDue {
                statusDue = start + 1.0 / 60
                publish(picture: false)
            }

            let position = machine.instructions, rest = machine.restInstructions, services = machine.scsiServices, sent = machine.networkFramesSent
            runSlice(&drawing)
            if machine.networkFramesSent != sent { pace.frameSent() }

            // A medium that went without the host taking it: the guest ejected it.
            for drive in NeXTMachine.Drive.allCases {
                let holds = holdsMedium(drive)
                if loaded[drive] == true, !holds {
                    gate.withLock { snapshot.ejections[drive, default: 0] += 1 }
                    onNews?()
                }
                loaded[drive] = holds
            }

            let now = Self.hostTime
            let way: GuestPace.Way = machine.soundOutputRunning || machine.soundInputRunning ? .exact : machine.scsiServices != services ? .disk : .free
            pace.passed(Double(machine.instructions - position) / rate, rest: Double(machine.restInstructions - rest) / rate, from: start, to: now, way)
            if pace.sleeps(at: now) { sleep(until: pace.due, called: pace.wakesFrom) }
        }
    }

    /// A guest millisecond; a quarter of one while the guest waits for the network.
    private func runSlice(_ drawing: inout DrawingWatch) {
        let end = machine.instructions + (pace.isWaiting ? slice / 4 : slice)
        while machine.instructions < end {
            let before = machine.instructions
            do {
                try machine.run(instructions: drawing.isDrawing ? min(DrawingWatch.lookEvery, end - before) : end - before, skippingIdle: true)
            } catch {
                failure = String(describing: error)
                return
            }
            guard machine.instructions != before else {
                failure = "CPU stopped"
                return
            }
            startupPicture.observe(kernelRunning: machine.translatesAddresses, videoWrites: machine.videoWrites)
            if drawing.ran(from: before, to: machine.instructions, writes: pictureWrites) { publish(picture: true) }
        }
    }

    private func resetMachine() {
        do {
            try machine.reset()
            failure = nil
        } catch {
            failure = String(describing: error)
        }
        pace.restart(at: Self.hostTime)
        startupPicture = StartupPicture(waitingForKernel: hidesStartupPicture)
        guard hidesStartupPicture else { return }
        video.cover(with: Self.black(machine), writes: machine.videoWrites)
        gate.withLock {
            snapshot.video = video.bytes
            snapshot.frame += 1
        }
    }

    private func deliver(_ input: Input) {
        switch input {
        case let .key(code, modifiers, down): machine.key(code, modifiers: modifiers, down: down)
        case let .move(dx, dy): machine.mouseMove(dx: dx, dy: dy)
        case let .moveAlone(dx, dy): machine.mouseMoveAlone(dx: dx, dy: dy)
        case let .button(left, down): machine.mouseButton(left: left, down: down)
        case .powerKey: machine.pressPowerKey()
        }
    }

    /// Hands the machine's state, and with `picture` any picture that changed, to `latest()`.
    private func publish(picture: Bool) {
        var newVideo: [UInt8]?, newBoard: [UInt8]?, boardSwitched = false
        if picture {
            if !startupPicture.hidden {
                newVideo = video.take(writes: machine.videoWrites) { machine.video.withUnsafeBytes($0) }
            }
            if let slot = machine.dimension?.board {
                boardSwitched = slot.displayEnabled != boardEnabled
                boardEnabled = slot.displayEnabled
                newBoard = board?.take(writes: slot.vramWrites) { take in slot.withVideoMemory { take($0) } }
            }
            if newVideo != nil || newBoard != nil { pace.showed() }
        }
        let instructions = machine.instructions, programCounter = machine.programCounter
        let soundRuns = machine.soundOutputRunning
        var isNews = newVideo != nil || newBoard != nil || boardSwitched || soundRuns != soundRan
        soundRan = soundRuns
        let shuttingDown = machine.isShuttingDown, kernelRunning = machine.hearsPowerKey, clockRAM = machine.clockRAM
        gate.withLock {
            if let newVideo {
                snapshot.video = newVideo
                snapshot.frame += 1
                snapshot.dimensionIsLatest = false
            }
            if let newBoard {
                snapshot.dimension = newBoard
                snapshot.dimensionIsLatest = true
            }
            if newBoard != nil || boardSwitched {
                snapshot.dimensionEnabled = boardEnabled
                snapshot.frame += 1
            }
            (snapshot.instructions, snapshot.programCounter) = (instructions, programCounter)
            isNews = isNews || snapshot.failure != failure || snapshot.shuttingDown != shuttingDown
            (snapshot.failure, snapshot.shuttingDown, snapshot.clockRAM) = (failure, shuttingDown, clockRAM)
            if let kernelRunning { snapshot.kernelRunning = kernelRunning }
        }
        if isNews { onNews?() }
    }
}
