// The emulation thread, written from CLEANROOM_SPEC.md (Part 5): it runs the machine a guest
// millisecond at a time, keeps guest time against the host's clock, takes input and media
// changes from other threads, and publishes a picture once the guest has finished drawing it.

import EmulatorAudio
import EmulatorMedia
import Foundation
import MacXTMachine

final class Emulator: @unchecked Sendable {
    enum Input: Sendable {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case move(dx: Int, dy: Int)
        /// A move delivered in full, apart from motion before and after it.
        case moveAlone(dx: Int, dy: Int)
        case button(left: Bool, down: Bool)
        case powerKey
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

    // MARK: - Working parts

    /// What other threads have asked for since the emulation thread last looked.
    private struct Requests {
        var inputs: [Input] = []
        var media: [(drive: NeXTMachine.Drive, medium: Media?)] = []
        var reset = false
        var paused = false
        var stopped = false

        /// True while nothing has been asked of the emulation thread.
        var idle: Bool {
            !paused && !stopped && !reset && inputs.isEmpty && media.isEmpty
        }
    }

    /// One pass of the loop: the requests it took, and whether it must keep real speed (while sound is
    /// played or recorded).
    private struct Turn {
        let inputs: [Input]
        let media: [(drive: NeXTMachine.Drive, medium: Media?)]
        let reset: Bool
        let paused: Bool
        let limited: Bool
    }

    /// Where guest time should stand against the host's clock.
    private struct Pace {
        var hostOrigin: Double
        var guestOrigin: Int
        /// The last pass ran as fast as the host allows.
        var ranFree = false

        mutating func restart(at now: Double, position: Int) {
            hostOrigin = now
            guestOrigin = position
        }

        /// The instruction count due by `now`. A guest that has fallen further behind than
        /// `lead` instructions is not made to catch up: time starts again from there.
        mutating func due(at now: Double, position: Int, rate: Double, lead: Int) -> Int {
            let wanted = guestOrigin + Int(max(0, now - hostOrigin) * rate)
            guard wanted > position + lead else { return wanted }
            restart(at: now, position: position + lead)
            return position + lead
        }
    }

    /// Tells a picture that is being drawn from one that is finished.
    private struct Drawing {
        /// While drawing, the machine runs this many instructions between looks.
        static let lookEvery = 1_000
        /// This many instructions without a picture write: the drawing is finished.
        static let quietAfter = 10_000

        var active = false
        var startedAt = 0
        var lastWrite = 0
        var seenWrites: Int
        /// Guest seconds a drawing may go on before it is shown unfinished.
        var limit: Double

        mutating func reset() {
            active = false
            startedAt = 0
            lastWrite = 0
        }
    }

    /// What was last published, kept by the emulation thread to see what is new.
    private struct Shown {
        var video: [UInt8]
        var videoWrites: Int
        var board: [UInt8]
        var boardWrites = 0
        var boardEnabled = false
    }

    /// Hide ROM diagnostics until the kernel has enabled translation and drawn a new picture.
    struct StartupPicture {
        var waitingForKernel: Bool
        var waitingForDrawing = false
        var writes = 0

        var hidden: Bool { waitingForKernel || waitingForDrawing }

        mutating func observe(kernelRunning: Bool, videoWrites: Int) {
            if waitingForKernel {
                writes = videoWrites
                if kernelRunning {
                    waitingForKernel = false
                    waitingForDrawing = true
                }
            } else if waitingForDrawing, videoWrites != writes {
                waitingForDrawing = false
            }
        }
    }

    // MARK: - State

    /// Held for `requests` and `snapshot`, and signalled whenever `requests` changes so the
    /// emulation thread can wait for an order instead of waking to look.
    private let gate = NSCondition()
    private var startupPicture: StartupPicture
    private let hidesStartupPicture: Bool
    private var requests = Requests()
    private var snapshot: Snapshot

    /// Touched only by the emulation thread once it has started.
    private let machine: NeXTMachine
    private var shown: Shown

    /// Guest instructions in a second, and in a millisecond.
    private let rate: Double
    private let slice: Int
    /// Bytes of the CPU board's video memory, and of the NeXTdimension board's, that are
    /// on the screen. Only these are compared and kept: the rest is never shown.
    private let pictureBytes: Int
    private let boardPictureBytes: Int

    /// Guest seconds a continuous drawer may keep its first picture back, and the interval
    /// at which its later ones are shown. Set before `start`.
    var longestDrawing = 1.0
    var drawingInterval = 0.1

    /// The machine's sound output ends up here.
    let sound = SoundBuffer()

    init(machine: NeXTMachine, hideStartupVideo: Bool = false) {
        self.machine = machine
        rate = Double(machine.instructionsPerSecond)
        slice = machine.instructionsPerSecond / 1_000
        machine.soundSink = sound

        let board = machine.dimension?.board
        hidesStartupPicture = hideStartupVideo && board == nil
        startupPicture = StartupPicture(waitingForKernel: hidesStartupPicture)
        boardPictureBytes = board.map { $0.rowPixels * $0.screen.height * 4 } ?? 0
        let blank = [UInt8](repeating: 0, count: boardPictureBytes)
        pictureBytes = machine.pictureBytes
        let video = hidesStartupPicture
            ? [UInt8](repeating: machine.color ? 0 : 0xFF, count: pictureBytes)
            : Array(machine.video.prefix(pictureBytes))
        shown = Shown(video: video, videoWrites: machine.videoWrites, board: blank)
        snapshot = Snapshot(video: shown.video, dimension: board == nil ? nil : blank,
                            programCounter: machine.programCounter)
    }

    // MARK: - From any thread

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "MacXT emulation"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func send(_ input: Input) {
        gate.lock()
        requests.inputs.append(input)
        gate.signal()
        gate.unlock()
    }

    /// nil ejects.
    func insert(_ media: Media?, in drive: NeXTMachine.Drive) {
        gate.lock()
        requests.media.append((drive, media))
        gate.signal()
        gate.unlock()
    }

    func latest() -> Snapshot {
        gate.lock()
        defer { gate.unlock() }
        return snapshot
    }

    func stop() {
        gate.lock()
        requests.stopped = true
        gate.signal()
        gate.unlock()
    }

    func reset() {
        gate.lock()
        requests.reset = true
        gate.signal()
        gate.unlock()
    }

    var isPaused: Bool {
        get {
            gate.lock()
            defer { gate.unlock() }
            return requests.paused
        }
        set {
            gate.lock()
            requests.paused = newValue
            gate.signal()
            gate.unlock()
        }
    }

    // MARK: - The emulation thread

    private static var hostTime: Double { ProcessInfo.processInfo.systemUptime }

    private var pictureWrites: Int {
        machine.videoWrites + (machine.dimension?.board.vramWrites ?? 0)
    }

    private func holdsMedium(_ drive: NeXTMachine.Drive) -> Bool {
        machine.hasMedia(in: drive) == true
    }

    /// Takes what was asked for; nil once the emulator has been stopped.
    private func nextTurn() -> Turn? {
        gate.lock()
        defer { gate.unlock() }
        if requests.stopped { return nil }
        let asked = requests
        requests.inputs = []
        requests.media = []
        requests.reset = false
        return Turn(inputs: asked.inputs, media: asked.media, reset: asked.reset, paused: asked.paused,
                    limited: machine.soundOutputRunning || machine.soundInputRunning)
    }

    /// Waits, while paused or halted, to be told; a paused MacXT costs no CPU.
    private func awaitOrder() {
        gate.lock()
        defer { gate.unlock() }
        while requests.idle { gate.wait(until: Date().addingTimeInterval(1)) }
    }

    private func run() {
        var failure: String?
        var pace = Pace(hostOrigin: Self.hostTime, guestOrigin: machine.instructions)
        var drawing = Drawing(seenWrites: pictureWrites, limit: longestDrawing)
        var statusDue = 0.0
        var idleUntil = 0.0
        var loaded: [NeXTMachine.Drive: Bool] = [:]
        for drive in NeXTMachine.Drive.allCases { loaded[drive] = holdsMedium(drive) }

        while let turn = nextTurn() {
            for change in turn.media {
                try? machine.insert(change.medium, in: change.drive)
                loaded[change.drive] = holdsMedium(change.drive)
            }
            if turn.reset {
                do {
                    try machine.reset()
                    failure = nil
                } catch {
                    failure = String(describing: error)
                }
                drawing.reset()
                // What the machine draws from here is new: it gets the long limit again.
                drawing.limit = longestDrawing
                startupPicture = StartupPicture(waitingForKernel: hidesStartupPicture)
                if hidesStartupPicture {
                    shown.video = [UInt8](repeating: machine.color ? 0 : 0xFF, count: pictureBytes)
                    shown.videoWrites = machine.videoWrites
                    gate.lock()
                    snapshot.video = shown.video
                    snapshot.frame += 1
                    gate.unlock()
                }
            }
            if turn.paused || failure != nil {
                publish(failure, picture: true)
                drawing.active = false
                awaitOrder()
                pace.restart(at: Self.hostTime, position: machine.instructions)
                continue
            }
            for input in turn.inputs {
                switch input {
                case let .key(code, modifiers, down): machine.key(code, modifiers: modifiers, down: down)
                case let .move(dx, dy): machine.mouseMove(dx: dx, dy: dy)
                case let .moveAlone(dx, dy): machine.mouseMoveAlone(dx: dx, dy: dy)
                case let .button(left, down): machine.mouseButton(left: left, down: down)
                case .powerKey: machine.pressPowerKey()
                }
            }

            let now = Self.hostTime
            let position = machine.instructions
            if drawing.active, Double(position - drawing.startedAt) / rate >= drawing.limit {
                // Still drawing after all this time: show what there is, and from now on often.
                publish(failure, picture: true)
                drawing.active = false
                drawing.limit = drawingInterval
            } else if now >= statusDue {
                statusDue = now + 1.0 / 60
                publish(failure, picture: false)
            }

            if turn.reset || !turn.limited || pace.ranFree { pace.restart(at: now, position: position) }
            pace.ranFree = !turn.limited
            let due = pace.due(at: now, position: position, rate: rate, lead: Int(rate * 0.03))
            let end = position + slice
            if turn.limited, end > due {
                Thread.sleep(forTimeInterval: min(0.002, Double(end - due) / rate))
                continue
            }

            let restBefore = machine.restInstructions
            let scsiBefore = machine.scsiServices
            while machine.instructions < end {
                let before = machine.instructions
                do {
                    try machine.run(instructions: drawing.active ? min(Drawing.lookEvery, end - before) : end - before,
                                    skippingIdle: true)
                } catch {
                    failure = String(describing: error)
                    break
                }
                let reached = machine.instructions
                if reached == before {
                    failure = "CPU stopped"
                    break
                }
                startupPicture.observe(kernelRunning: machine.translatesAddresses,
                                       videoWrites: machine.videoWrites)
                let writes = pictureWrites
                if writes != drawing.seenWrites {
                    drawing.seenWrites = writes
                    drawing.lastWrite = reached
                    if !drawing.active {
                        drawing.active = true
                        drawing.startedAt = before
                    }
                } else if drawing.active, reached - drawing.lastWrite >= Drawing.quietAfter {
                    publish(failure, picture: true)
                    drawing.active = false
                    drawing.limit = longestDrawing
                }
            }

            // A medium that went without the host taking it: the guest ejected it.
            for drive in NeXTMachine.Drive.allCases {
                let holds = holdsMedium(drive)
                if loaded[drive] == true, !holds {
                    gate.lock()
                    snapshot.ejections[drive, default: 0] += 1
                    gate.unlock()
                }
                loaded[drive] = holds
            }

            if !turn.limited, machine.scsiServices != scsiBefore {
                // Rest spent waiting on the disk is not slept: the disk is as fast as the host.
                idleUntil = 0
            } else if !turn.limited {
                // Time the guest spent resting passes at its real length.
                let rested = Double(machine.restInstructions - restBefore) / rate
                idleUntil = max(idleUntil, Self.hostTime - 0.005) + rested
                let wait = idleUntil - Self.hostTime
                if wait > 0.001 { Thread.sleep(forTimeInterval: wait) }
            }
        }
    }

    /// Hands the machine's state, and with `picture` any picture that changed, to `latest()`.
    private func publish(_ failure: String?, picture: Bool) {
        var video: [UInt8]?
        var boardPicture: [UInt8]?
        var boardEnabled = shown.boardEnabled

        if picture {
            let writes = machine.videoWrites
            if !startupPicture.hidden, writes != shown.videoWrites {
                shown.videoWrites = writes
                let count = pictureBytes
                let before = shown.video
                // Read in place: taking the array would have the guest's next write copy all of it.
                let fresh: [UInt8]? = machine.video.withUnsafeBytes { memory in
                    let part = UnsafeRawBufferPointer(rebasing: memory.prefix(count))
                    let same = before.withUnsafeBytes { memcmp($0.baseAddress, part.baseAddress, part.count) == 0 }
                    return same ? nil : [UInt8](part)
                }
                if let fresh {
                    shown.video = fresh
                    video = fresh
                }
            }
            if let slot = machine.dimension {
                boardEnabled = slot.board.displayEnabled
                let boardWrites = slot.board.vramWrites
                if boardWrites != shown.boardWrites {
                    shown.boardWrites = boardWrites
                    let count = boardPictureBytes
                    let before = shown.board
                    let fresh: [UInt8]? = slot.board.withVideoMemory { memory in
                        let part = UnsafeRawBufferPointer(rebasing: memory.prefix(count))
                        let same = before.withUnsafeBytes { memcmp($0.baseAddress, part.baseAddress, part.count) == 0 }
                        return same ? nil : [UInt8](part)
                    }
                    if let fresh {
                        shown.board = fresh
                        boardPicture = fresh
                    }
                }
            }
        }

        let boardChanged = boardPicture != nil || boardEnabled != shown.boardEnabled
        shown.boardEnabled = boardEnabled
        let instructions = machine.instructions
        let programCounter = machine.programCounter
        let shuttingDown = machine.isShuttingDown
        let kernelRunning = machine.hearsPowerKey
        let clockRAM = machine.clockRAM
        gate.lock()
        if let video {
            snapshot.video = video
            snapshot.frame += 1
            snapshot.dimensionIsLatest = false
        }
        if let boardPicture {
            snapshot.dimension = boardPicture
            snapshot.dimensionIsLatest = true
        }
        if boardChanged {
            snapshot.dimensionEnabled = boardEnabled
            snapshot.frame += 1
        }
        snapshot.instructions = instructions
        snapshot.programCounter = programCounter
        snapshot.failure = failure
        snapshot.shuttingDown = shuttingDown
        if let kernelRunning { snapshot.kernelRunning = kernelRunning }
        snapshot.clockRAM = clockRAM
        gate.unlock()
    }
}
