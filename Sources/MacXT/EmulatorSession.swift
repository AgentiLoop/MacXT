// Clean-room window model: setup mapping, command-line options, start/pause/reset, media rules,
// network services and display refresh, written from CLEANROOM_SPEC.md (6.1-6.7) only.

import EmulatorAudio
import EmulatorDisplay
import EmulatorMediaHost
import GuestBrowserHost
import MB8795Ethernet
import MC68HC68T1
import I860
import NeXTdimension
import PostScriptPrinting
import SCSITargetKit
import UserModeNetwork
import AppKit
import MetalKit
import SwiftUI

/// The window's machine: its ROM and disk images, the emulation thread, the picture and
/// the sound. `--rom PATH`, `--hd PATH` (writable hard disk image, SCSI ID 0) and
/// `--cd PATH` (the disc in the CD-ROM drive at the next ID: an image, or a host drive's
/// device) and `--floppy PATH` (the disk in the floppy drive, written in place; read-only
/// with `--floppy-locked`) on the command line choose the files and start at once;
/// `--no-network` leaves the Ethernet connector empty and `--network-speed 100` (1000,
/// 2500) makes the link faster than 10 Mb (Machine > Network Speed);
/// `--super-charger 2` (4) is Machine > Super Charger (`--super-turbo` remains an alias);
/// `--no-atc-fix` turns off Machine > ATC Sound Fix (`ATCFrameCounts`);
/// `--color` makes the machine a NeXTstation Color and `--turbo` a turbo board (NeXTcube
/// Turbo, or with `--color` NeXTstation Turbo Color), which needs a turbo ROM.
/// `--screen 1920x1080` gives the machine that screen, or with `--dimension` the
/// board (Machine > Screen Size).
/// `--dimension PATH` installs a NeXTdimension board with that EEPROM image in a NeXTcube.
///
/// Opened without options, the window has the setup it had last, from the user defaults
/// (`MachineStore`), and waits for Start; see MachineSetup.swift.
@MainActor
final class EmulatorSession: ObservableObject {
    typealias Screen = SessionScreen

    @Published var model: CPUModel = .m68040 { didSet { remember() } }
    @Published var machine: MachineType = .cube {
        didSet {
            // Each kind of board has its own ROM, which comes with the board.
            if !restoring, machine.romKind != oldValue.romKind { romURL = roms[machine.romKind] }
            remember()
        }
    }
    @Published var running = false
    @Published var limitsSpeed = false { didSet { emulator?.limitsSpeed = limitsSpeed; remember() } }
    /// Machine > Screen Size: the next machine started has a screen of that size, if it
    /// has a 68040; with a NeXTdimension board that is the board's screen, and the
    /// MegaPixel Display keeps 1120 by 832 (`ScreenSize`).
    @Published var screenSizeChoice = ScreenSize.standard { didSet { remember() } }
    /// The ROM of the machine chosen. One chosen by hand is from then on the ROM of every
    /// machine with that kind of board (`roms`).
    @Published var romURL: URL? {
        didSet {
            if !restoring, let romURL, roms[machine.romKind] != romURL { roms[machine.romKind] = romURL }
            remember()
        }
    }
    @Published var hardDiskURL: URL? { didSet { remember() } }
    /// The disc in the CD-ROM drive: an image file, or the device of a disc in one of the
    /// host's drives. Change it with `insert(_:in:)`.
    @Published private(set) var cdURL: URL? { didSet { remember() } }
    /// Machine > CD-ROM Drive. NeXTSTEP waits some 15 seconds for an empty drive while it
    /// starts up, so the drive can be left out; a machine started with a disc has it anyway.
    @Published var cdDrive = true { didSet { remember() } }
    /// True while the running machine has a CD-ROM drive to put a disc in.
    @Published private(set) var hasCDDrive = false
    /// The disk in the floppy drive: an image file of 720 KiB, 1.44 MiB or 2.88 MiB, which
    /// the guest writes to unless `floppyLocked` is set.
    @Published private(set) var floppyURL: URL? { didSet { remember() } }
    @Published private(set) var floppyLocked = false { didSet { remember() } }
    /// Machine > Network. On, the next machine started has its Ethernet connector on a
    /// private network whose gateway is this Mac (`UserNetwork`).
    @Published var networkOn = true { didSet { remember() } }
    /// Machine > Network Speed: the speed of the next machine's Ethernet link in megabits
    /// a second, one of `Ethernet.speeds`.
    @Published var networkSpeed = 10 { didSet { remember() } }
    /// Machine > Super Charger: the next machine started does two or four times the processor
    /// and memory work in the same time of its devices, whatever machine it is
    /// (`MachineSpeed`). Not the turbo boards, which are other machines.
    @Published var superCharger = MachineSpeed.normal { didSet { remember() } }
    /// Machine > i860: the processor of the next machine's NeXTdimension board, an i860 XR
    /// (the board's own) or an i860 XP.
    @Published var i860Model = I860Model.xr { didSet { remember() } }
    /// The Super Charger setting the machine that runs was started with.
    private(set) var machineSuperCharger = MachineSpeed.normal
    /// Machine > Sound. Off, the guest still plays its sounds but none is heard.
    @Published var soundOn = true { didSet { emulator?.sound.isMuted = !soundOn; remember() } }
    /// Machine > ATC Sound Fix. On, the next machine started passes ATC sounds whose frames
    /// have a zero byte count to the DSP so that it plays them (`ATCFrameCounts`).
    @Published var atcSoundFix = true { didSet { remember() } }
    /// The EEPROM image of a NeXTdimension board; with it the board is in slot 2.
    @Published var dimensionURL: URL? {
        didSet {
            if !restoring, let dimensionURL, roms[.dimension] != dimensionURL { roms[.dimension] = dimensionURL }
            remember()
        }
    }
    @Published var screen: Screen = .automatic { didSet { remember() } }
    /// The ROM for each kind of board, chosen once: picking a machine picks its ROM.
    @Published var roms: [ROMKind: URL] = [:] { didSet { if remembers { store?.roms = roms } } }
    /// The machines saved by name with Save Current as….
    @Published var machines: [SavedMachine] = [] { didSet { store?.machines = machines } }
    /// The saved machine that was chosen or saved last, if any.
    @Published var savedName: String? { didSet { remember() } }
    /// Manage Machines… shows the list of saved machines.
    @Published var managingMachines = false
    /// Where the setup is remembered between launches, or nil to remember nothing.
    let store: MachineStore?
    /// False for a window opened with options on the command line: it has what they say
    /// and no more, and leaves what is remembered as it was.
    let remembers: Bool
    // True while a whole setup is being put in place: nothing is written until it is.
    private var restoring = false
    /// Debug > Log Status. While on, the status line (state, instruction count and program
    /// counter, once a second while it changes) and the start and failure messages go to
    /// ~/Library/Logs/MacXT/MacXT-<process ID>.log, beginning with the latest one.
    @Published var logsStatus = false { didSet { if logsStatus && !oldValue { record(status) } } }
    /// Shown at the right end of the toolbar while the machine is not running: "Safe to quit
    /// MacXT" once the guest has powered itself down, otherwise what halted it or kept it
    /// from starting. While the machine runs, `shutdownNotice` while the guest's system
    /// shuts down, or why its picture cannot be drawn, if it cannot.
    @Published private(set) var notice: String?
    /// The toolbar shows this one with dots that come and go after it (`WaitingNotice`).
    static let shutdownNotice = "Please wait for system shutdown"
    /// True while the window has the mouse captured: the toolbar then says at its right
    /// end how to get it back.
    @Published private(set) var mouseCaptured = false
    /// True once a machine was started: Pause and Reset have one to act on.
    @Published private(set) var hasMachine = false
    private static let poweredDown = String(describing: RTCSerial.Unsupported.powerDown)
    let renderer: MetalDisplay?
    private var emulator: Emulator?
    private var player: SoundPlayer?
    private var network: UserNetwork?
    /// True while the running machine is on the network.
    var hasNetwork: Bool { network != nil }
    private var seenEjections: [NeXTMachine.Drive: Int] = [:]
    private var mediaNotice: String?
    private var shownFrame = -1
    private var shownDimension = false
    private var color = false
    private var turbo = false
    private var screenSize = ScreenSize.standard
    private var boardScreenSize = ScreenSize.standard
    private weak var view: GuestView?
    private var status = "Choose a machine and disk images, then Start."
    private var reportedAt = 0.0
    // Held while there is a machine, so that App Nap does not slow it down while the
    // window is covered or unused.
    private var activity: (any NSObjectProtocol)?
    private var watchTimer: Timer?
    private var displayWatch = SessionDisplayWatch()

    init(store: MachineStore? = nil, arguments: [String] = CommandLine.arguments) {
        let scripted = arguments.dropFirst().contains { $0.hasPrefix("--") }
        self.store = store
        remembers = store != nil && !scripted
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw DisplayError.resource("Metal device") }
            renderer = try MetalDisplay(device: device)
        } catch {
            renderer = nil
            status = "Metal initialization failed: \(error)"
        }
        renderer?.onRefresh = { [weak self] in self?.refresh() }
        roms = store?.roms ?? [:]
        machines = store?.machines ?? []
        if remembers, let last = store?.last {
            setup = last.setup
            savedName = last.name.isEmpty ? nil : last.name
        }
        watchHostDiscs()
        guard scripted else { return }
        for index in arguments.indices where arguments[index] == "--cpu" {
            guard arguments.indices.contains(index + 1), arguments[index + 1] == "68040" else {
                notice = "MacXT supports only 68040 machines; --cpu requires 68040."
                return
            }
        }
        func path(after flag: String) -> URL? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return URL(fileURLWithPath: arguments[index + 1])
        }
        // The machine first: choosing another kind of board brings that board's ROM along.
        machine = MachineType(color: arguments.contains("--color"), turbo: arguments.contains("--turbo"))
        romURL = path(after: "--rom")
        hardDiskURL = path(after: "--hd")
        cdURL = path(after: "--cd")
        cdDrive = !arguments.contains("--no-cd-drive")
        floppyURL = path(after: "--floppy")
        floppyLocked = arguments.contains("--floppy-locked")
        soundOn = !arguments.contains("--no-sound")
        atcSoundFix = !arguments.contains("--no-atc-fix")
        networkOn = !arguments.contains("--no-network")
        if let index = arguments.firstIndex(of: "--network-speed"), arguments.indices.contains(index + 1),
           let speed = Int(arguments[index + 1]), Ethernet.speeds.contains(speed) {
            networkSpeed = speed
        }
        if let index = arguments.firstIndex(of: "--super-charger") ?? arguments.firstIndex(of: "--super-turbo"), arguments.indices.contains(index + 1),
           let speed = Int(arguments[index + 1]).flatMap(MachineSpeed.init(rawValue:)) {
            superCharger = speed
        }
        dimensionURL = path(after: "--dimension")
        if let index = arguments.firstIndex(of: "--i860"), arguments.indices.contains(index + 1) {
            switch arguments[index + 1].lowercased() {
            case "xp": i860Model = .xp
            case "xr": i860Model = .xr
            default: break
            }
        }
        if let index = arguments.firstIndex(of: "--screen"), arguments.indices.contains(index + 1) {
            screenSizeChoice = ScreenSize.all.first { $0.option == arguments[index + 1] } ?? .standard
        }
        if romURL != nil { start() }
    }

    /// Everything that is chosen before Start, as it is remembered and saved. Set, it is
    /// what the next Start builds: a machine that is running keeps what it has, also in
    /// its drives.
    var setup: MachineSetup {
        get {
            MachineSetup(model: model, machine: machine, rom: romURL?.path, dimension: dimensionURL?.path,
                         screen: screenSizeChoice, hardDisk: hardDiskURL?.path, cd: cdURL?.path,
                         floppy: floppyURL?.path, floppyLocked: floppyLocked, realSpeed: limitsSpeed,
                         cdDrive: cdDrive, network: networkOn, sound: soundOn, display: screen, atcSoundFix: atcSoundFix ? nil : false,
                         networkSpeed: networkSpeed == 10 ? nil : networkSpeed,
                         superCharger: superCharger == .normal ? nil : superCharger.rawValue,
                         i860XP: i860Model == .xp ? true : nil)
        }
        set {
            func url(_ path: String?) -> URL? { path.map { URL(fileURLWithPath: $0) } }
            restoring = true
            model = newValue.model
            machine = newValue.machine
            romURL = url(newValue.rom)
            dimensionURL = url(newValue.dimension)
            screenSizeChoice = ScreenSize.all.contains(newValue.screen) ? newValue.screen : .standard
            hardDiskURL = url(newValue.hardDisk)
            cdURL = url(newValue.cd)
            floppyURL = url(newValue.floppy)
            floppyLocked = newValue.floppyLocked && newValue.floppy != nil
            limitsSpeed = newValue.realSpeed
            cdDrive = newValue.cdDrive
            networkOn = newValue.network
            soundOn = newValue.sound
            atcSoundFix = newValue.atcSoundFix ?? true
            networkSpeed = newValue.networkSpeed.flatMap { Ethernet.speeds.contains($0) ? $0 : nil } ?? 10
            superCharger = newValue.superCharger.flatMap(MachineSpeed.init(rawValue:)) ?? .normal
            i860Model = newValue.i860XP == true ? .xp : .xr
            screen = newValue.display
            restoring = false
            remember()
        }
    }

    /// Writes the setup to the user defaults, where the next launch finds it.
    private func remember() {
        guard remembers, !restoring else { return }
        store?.last = SavedMachine(name: savedName ?? "", setup: setup)
    }

    /// The size the next machine started has: the one chosen, if its board can have it.
    var screenSizeAtStart: ScreenSize { takes(screenSizeChoice) ? screenSizeChoice : .standard }

    /// Whether the machine chosen has a screen that can be of that size: the boards' own,
    /// or with a 68040 any.
    func takes(_ size: ScreenSize) -> Bool { size == .standard || model == .m68040 }

    /// A file's name for the toolbar, which says so when the file is no longer there.
    func name(of url: URL?) -> String? { SessionDiskActions.name(of: url) }

    /// The selected optical drive's name, or the selected image's filename.
    var cdName: String? {
        guard let cdURL else { return nil }
        return hostDiscs.first(where: { $0.url == cdURL })?.name ?? name(of: cdURL)
    }

    func attach(_ view: GuestView) {
        view.onInput = { [weak self] input in self?.emulator?.send(input) }
        view.onCaptureChange = { [weak self] captured in self?.mouseCaptured = captured }
        // Told while the window is laid out, so the menu hears of it afterwards.
        view.onScaleChange = { [weak self] scale in
            DispatchQueue.main.async { if self?.windowScale != scale { self?.windowScale = scale } }
        }
        view.screen = screenSize
        self.view = view
        guard watchTimer == nil else { return }
        // In the common modes: it also runs while a menu or a panel is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.watch() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    /// The picture's size in percent of the guest screen, while it is one of those in
    /// the Window menu (`ScreenSize.windowScales`).
    @Published private(set) var windowScale: Int?
    func setWindowScale(_ percent: Int) { view?.setScale(percent) }
    func windowFits(_ percent: Int) -> Bool { view?.fits(percent) ?? false }

    func choose(_ title: String, in folder: String) -> URL? { SessionDiskActions.choose(title, in: folder) }
    @Published private(set) var creatingDiskImage = false

    func newBlankHardDisk() { SessionDiskActions.newBlankHardDisk(session: self) }
    func createBootableOpenStepCD() {
        SessionDiskActions.createBootableOpenStepCD(session: self) { self.creatingDiskImage = $0 }
    }

    /// The medium in one of the removable drives.
    func url(in drive: NeXTMachine.Drive) -> URL? {
        switch drive {
        case .cdROM: cdURL
        case .floppy: floppyURL
        }
    }

    /// Puts the image or device at `url` in `drive`, or with nil ejects what is there. A
    /// running machine sees the change at once; otherwise it is what the next one starts
    /// with. A floppy disk is write-protected when `locked` is set.
    func insert(_ url: URL?, in drive: NeXTMachine.Drive, locked: Bool = false) {
        // Consume guest ejections before deciding whether a disc is still attached.
        if drive == .cdROM {
            refresh()
            if let url, url == cdURL { return }
        }
        if drive == .cdROM, cdURL != nil, emulator != nil, hasCDDrive,
           emulator?.latest().failure != Self.poweredDown {
            mediaNotice = "Eject the CD-ROM inside the guest first (Workspace: Disk > Eject). MacXT will keep the disc attached until the guest ejects it."
            notice = mediaNotice
            return
        }
        do {
            let media = try url.map { try SessionDiskActions.media(at: $0, for: drive, locked: locked) }
            switch drive {
            case .cdROM: cdURL = url
            case .floppy:
                floppyURL = url
                floppyLocked = locked && url != nil
            }
            emulator?.insert(media, in: drive)
            // A machine started without the drive gets the disc at its next start.
            mediaNotice = drive == .cdROM && url != nil && emulator != nil && !hasCDDrive
                ? "The disc will be in the CD-ROM drive after the next Start: this machine was started without the drive" : nil
        } catch {
            mediaNotice = "Could not insert \(url?.lastPathComponent ?? ""): \(error)"
        }
        notice = mediaNotice
    }

    static let toolsDisk = SessionDiskActions.toolsDisk

    /// Creates an empty floppy disk image of `bytes` at a place the user chooses and puts
    /// it in the drive. The guest has to initialize it.
    func insertBlankFloppy(bytes: Int) {
        SessionDiskActions.insertBlankFloppy(bytes: bytes, session: self) {
            mediaNotice = $0
            notice = mediaNotice
        }
    }

    /// The discs in this Mac's CD-ROM drives, looked up every few seconds for the Disk menu.
    @Published private(set) var hostDiscs = HostDisc.inserted()
    private var discTimer: Timer?

    private func watchHostDiscs() {
        discTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            let discs = HostDisc.inserted()
            Task { @MainActor in if self?.hostDiscs != discs { self?.hostDiscs = discs } }
        }
    }

    /// Builds the machine from the chosen files and starts it. The hard disk takes SCSI
    /// ID 0 and the CD-ROM drive the next ID, so an installed hard disk is the startup disk.
    func start() {
        guard model == .m68040 else {
            let message = "Could not start: \(MachineError.needs68040) Choose a supported machine from the Machine menu."
            notice = message
            report(message)
            return
        }
        guard let romURL else { return }
        emulator?.stop()
        emulator = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        player?.stop()
        player = nil
        network?.stop()
        network = nil
        running = false
        hasMachine = false
        hasCDDrive = false
        notice = nil
        mediaNotice = nil
        // A remembered file may have been moved or deleted since.
        if let missing = [romURL, hardDiskURL, cdURL, floppyURL, dimensionURL].compactMap({ $0 })
            .first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            let message = "Could not start: \(missing.path) is missing"
            notice = message
            report(message)
            return
        }
        do {
            var targets: [Int: SCSITarget] = [:]
            if let hardDiskURL { targets[0] = try SCSITarget(writableDisk: hardDiskURL) }
            if cdDrive || cdURL != nil {
                targets[targets.count] = try SCSITarget(cdROMDrive: cdURL.map { try SessionDiskActions.media(at: $0, for: .cdROM) })
            }
            // The clock chip starts at the host's time; see `SCSITarget.clockTime`.
            let now = Int(Date().timeIntervalSince1970)
            for id in targets.keys { targets[id]?.clockTime = now }
            let machine = try NeXTMachine(rom: Data(contentsOf: romURL), model: model, machine: self.machine,
                                          // With a NeXTdimension board the size is that of the board's
                                          // screen, and the MegaPixel Display keeps its own.
                                          screen: dimensionURL == nil ? screenSizeAtStart : .standard,
                                          scsiTargets: targets,
                                          dimensionROM: dimensionURL.map { try Data(contentsOf: $0) },
                                          dimensionScreen: screenSizeAtStart,
                                          floppyDrive: true, speed: superCharger)
            machineSuperCharger = machine.bus.speed
            machine.bus.dimension?.cpu.reset(model: i860Model)
            if let floppyURL { try machine.insert(SessionDiskActions.media(at: floppyURL, for: .floppy, locked: floppyLocked), in: .floppy) }
            machine.bus.atcFrameCountsEnabled = atcSoundFix
            if networkOn {
                let network = UserNetwork()
                // The WebBrowser application in the machine connects to this.
                network.addService(port: WebBrowserProtocol.port) { WebBrowserService() }
                machine.bus.networkSpeed = networkSpeed
                let info = SystemInfoReport(machine: machine)
                network.addService(port: SystemInfoReport.port) { SystemInfoService(report: info) }
                network.addService(port: SystemInfoReport.clipboardPort) { SystemInfoClipboardService(report: info) }
                network.addService(port: PostScriptPrintService.port) { PostScriptPrintService() }
                network.addService(port: RawPostScriptPrintService.port) { RawPostScriptPrintService() }
                self.network = network
                machine.bus.network = network
            }
            color = machine.bus.color
            turbo = machine.bus.turbo
            screenSize = machine.bus.screen
            boardScreenSize = machine.bus.dimension?.board.screen ?? .standard
            view?.screen = screenSize
            shownDimension = false
            shownFrame = -1
            let emulator = Emulator(machine: machine)
            emulator.limitsSpeed = limitsSpeed
            emulator.sound.isMuted = !soundOn
            emulator.start()
            self.emulator = emulator
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "A NeXT machine is running")
            hasCDDrive = machine.hasMedia(in: .cdROM) != nil
            player = SoundPlayer(buffer: emulator.sound)
            seenEjections = [:]
            running = true
            hasMachine = true
            report("Started \(romURL.lastPathComponent)")
        } catch {
            notice = "Could not start: \(error)"
            report("Could not start: \(error)")
        }
    }

    func togglePause() {
        guard let emulator else { return }
        emulator.isPaused.toggle()
        running = !emulator.isPaused
    }

    func reset() { emulator?.reset() }

    /// Called by the renderer at every display refresh: hands it the guest's picture when
    /// that changed, and brings the status line up to date once a second.
    func refresh() {
        guard let emulator else { return }
        let snapshot = emulator.latest()
        let board = snapshot.dimension != nil
            && (screen == .dimension || (screen == .automatic && snapshot.dimensionIsLatest))
        if snapshot.frame != shownFrame || board != shownDimension {
            shownFrame = snapshot.frame
            shownDimension = board
            if board, let vram = snapshot.dimension {
                renderer?.upload(DimensionBoard.rgba(vram: vram, enabled: snapshot.dimensionEnabled, screen: boardScreenSize),
                                 screen: boardScreenSize)
            } else {
                renderer?.upload(NeXTBus.rgba(video: snapshot.video, color: color, turbo: turbo, screen: screenSize),
                                 screen: screenSize)
            }
            // The window has the size of the screen it shows.
            view?.screen = board ? boardScreenSize : screenSize
        }
        player?.service()
        // A medium the guest ejected is no longer in its drive.
        for (drive, count) in snapshot.ejections where count != seenEjections[drive, default: 0] {
            seenEjections[drive] = count
            switch drive {
            case .cdROM: cdURL = nil; mediaNotice = nil
            case .floppy: floppyURL = nil; floppyLocked = false
            }
        }
        let stopped = snapshot.failure.map { $0 == Self.poweredDown ? "Safe to quit MacXT" : "Halted: \($0)" }
            ?? (snapshot.shuttingDown ? Self.shutdownNotice : nil) ?? mediaNotice
            ?? renderer?.failure.map { "The picture cannot be drawn: \($0)" }
        if stopped != notice { notice = stopped }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - reportedAt >= 1 else { return }
        reportedAt = now
        let state = snapshot.failure.map { "Halted: \($0)" } ?? (running ? "Running" : "Paused")
        let next = String(format: "%@ | %d million instructions | PC $%08X", state,
                          snapshot.instructions / 1_000_000, snapshot.programCounter)
        if next != status { report(next) }
    }

    private func watch() {
        displayWatch.watch(renderer: renderer, emulator: emulator, view: view, shownFrame: shownFrame, running: running)
    }

    private func report(_ line: String) {
        status = line
        if logsStatus { record(line) }
    }

    private func record(_ line: String) { DiagnosticLog.shared.write(line) }
}
