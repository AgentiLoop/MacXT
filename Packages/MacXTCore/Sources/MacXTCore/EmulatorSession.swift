// The window's model, written from CLEANROOM_SPEC.md (6.1–6.7): the setup the user has
// chosen and how it is remembered, the command-line options, building and starting a
// machine, the rules for changing media under a running guest, and what each display
// refresh shows.

import AppKit
import EmulatorAudio
import EmulatorDisplay
import EmulatorMedia
import EmulatorMediaHost
import GuestBrowserHost
import I860
import MB8795Ethernet
import MC68HC68T1Clock
import MetalKit
import NeXTdimension
import PostScriptPrinting
import SCSITargetKit
import SwiftUI
import UserModeNetwork

@MainActor
final class EmulatorSession: ObservableObject {
    typealias Screen = SessionScreen

    static let shutdownNotice = "Please wait for system shutdown"
    static let toolsDisk = SessionDiskActions.toolsDisk
    /// What the machine halts with when the guest switches the power off.
    private static let poweredDown = String(describing: RTCSerial.Unsupported.powerDown)

    // MARK: - Helpers

    /// The words of a command line, read as options.
    private struct Options {
        let words: [String]

        /// A window opened with options is a script's: it neither reads nor writes what is remembered.
        var scripted: Bool { words.dropFirst().contains { $0.hasPrefix("--") } }

        func has(_ flag: String) -> Bool { words.contains(flag) }

        func value(_ flag: String) -> String? {
            guard let at = words.firstIndex(of: flag), words.indices.contains(at + 1) else { return nil }
            return words[at + 1]
        }

        func file(_ flag: String) -> URL? { value(flag).map { URL(fileURLWithPath: $0) } }

        func number(_ flags: String...) -> Int? {
            flags.lazy.compactMap { value($0) }.first.flatMap { Int($0) }
        }

        /// Whether some `--cpu` names anything but the one processor there is.
        var refusesCPU: Bool {
            words.indices.contains { words[$0] == "--cpu" && value(at: $0 + 1) != "68040" }
        }

        private func value(at index: Int) -> String? { words.indices.contains(index) ? words[index] : nil }
    }

    /// What the running machine was built as; the picture is converted by these.
    private struct Built {
        var color = false
        var turbo = false
        var screen = ScreenSize.standard
        var boardScreen = ScreenSize.standard
    }

    /// What the window shows now.
    private struct Showing {
        var frame = -1
        var board = false
    }

    // MARK: - The setup (every change is remembered)

    @Published var model: CPUModel = .m68040 { didSet { remember() } }

    /// Each kind of board has its own ROM: another kind brings its ROM along.
    @Published var machine: MachineType = .cube {
        didSet {
            if !restoring, machine.romKind != oldValue.romKind { romURL = roms[machine.romKind] }
            remember()
        }
    }

    /// Real speed.
    @Published var limitsSpeed = false {
        didSet {
            emulator?.limitsSpeed = limitsSpeed
            remember()
        }
    }

    @Published var screenSizeChoice = ScreenSize.standard { didSet { remember() } }

    /// A ROM chosen by hand is from then on the ROM of this kind of board.
    @Published var romURL: URL? {
        didSet {
            if !restoring, let romURL, roms[machine.romKind] != romURL { roms[machine.romKind] = romURL }
            remember()
        }
    }

    @Published var hardDiskURL: URL? { didSet { remember() } }
    @Published var ssdURL: URL? { didSet { remember() } }
    @Published var ssdReadOnly = false { didSet { remember() } }
    @Published var startupSSD = false { didSet { remember() } }
    @Published var ssdBootstrapURL: URL? { didSet { remember() } }
    @Published private(set) var startedVolume = "Not started"
    var startupDiskURL: URL? { startupSSD ? ssdBootstrapURL : hardDiskURL }
    @Published private(set) var cdURL: URL? { didSet { remember() } }
    @Published var cdDrive = true { didSet { remember() } }
    @Published private(set) var floppyURL: URL? { didSet { remember() } }
    @Published private(set) var floppyLocked = false { didSet { remember() } }
    @Published var networkOn = true { didSet { remember() } }
    /// Megabits a second.
    @Published var networkSpeed = 10 { didSet { remember() } }
    @Published var superCharger = MachineSpeed.normal { didSet { remember() } }
    @Published var verboseBoot = true { didSet { remember() } }
    /// The processor of the next machine's NeXTdimension board.
    @Published var i860Model = I860Model.xr { didSet { remember() } }

    @Published var soundOn = true {
        didSet {
            emulator?.sound.isMuted = !soundOn
            remember()
        }
    }

    @Published var atcSoundFix = true { didSet { remember() } }

    @Published var dimensionURL: URL? {
        didSet {
            if !restoring, let dimensionURL, roms[.dimension] != dimensionURL { roms[.dimension] = dimensionURL }
            remember()
        }
    }

    /// Show Display.
    @Published var screen: Screen = .automatic { didSet { remember() } }

    @Published var roms: [ROMKind: URL] = [:] {
        didSet { if remembers, !restoring { store?.roms = roms } }
    }

    @Published var machines: [SavedMachine] = [] {
        didSet { if !restoring { store?.machines = machines } }
    }

    @Published var savedName: String? { didSet { remember() } }

    // MARK: - The state of the window

    @Published var running = false
    @Published var managingMachines = false
    @Published var logsStatus = false {
        didSet { if logsStatus { DiagnosticLog.shared.write(status) } }
    }

    @Published private(set) var hasCDDrive = false
    @Published private(set) var hasMachine = false
    @Published private(set) var notice: String?
    @Published private(set) var mouseCaptured = false
    @Published private(set) var windowScale: Int?
    @Published private(set) var creatingDiskImage = false
    @Published private(set) var hostDiscs = HostDisc.inserted()

    /// The Super Charger setting the running machine was built with.
    private(set) var machineSuperCharger = MachineSpeed.normal

    let store: MachineStore?
    /// Whether the setup is kept for the next launch.
    let remembers: Bool
    let renderer: MetalDisplay?

    var hasNetwork: Bool { network != nil }

    /// Set while a whole setup is being copied in, so that nothing is remembered half-way.
    private var restoring = false

    private var emulator: Emulator?
    private var player: SoundPlayer?
    private var network: UserNetwork?
    private var activity: (any NSObjectProtocol)?
    private weak var view: GuestView?

    private var built = Built()
    private var showing = Showing()
    private var heardEjections: [NeXTMachine.Drive: Int] = [:]
    /// What the session itself has to say (media, starting), under anything the machine says.
    private var ownNotice: String?
    private var status = "Choose a machine and disk images, then Start."
    private var statusAt = 0.0
    private var displayWatch = SessionDisplayWatch()
    private var watchTimer: Timer?

    // MARK: - Opening

    init(store: MachineStore? = nil, arguments: [String] = CommandLine.arguments) {
        let options = Options(words: arguments)
        self.store = store
        remembers = store != nil && !options.scripted
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw DisplayError.resource("no Metal device") }
            renderer = try MetalDisplay(device: device)
        } catch {
            renderer = nil
            status = "Metal initialization failed: \(error)"
        }
        renderer?.onRefresh = { [weak self] in self?.refresh() }
        open(options)
    }

    private func open(_ options: Options) {
        if let store {
            let last = remembers ? store.last : nil
            restoring = true
            roms = store.roms
            machines = store.machines
            savedName = last.flatMap { $0.name.isEmpty ? nil : $0.name }
            restoring = false
            if let last { setup = last.setup }
        }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                let found = HostDisc.inserted()
                if found != self.hostDiscs { self.hostDiscs = found }
            }
        }
        if options.scripted { follow(options) }
    }

    /// A scripted window: the options say what the machine is, and a ROM starts it.
    private func follow(_ options: Options) {
        if options.refusesCPU {
            return say("MacXT supports only 68040 machines; --cpu requires 68040.")
        }
        // The board first, so that its ROM follows it.
        machine = MachineType(color: options.has("--color"), turbo: options.has("--turbo"))
        let rom = options.file("--rom")
        if let rom { romURL = rom }
        if let disk = options.file("--hd") { hardDiskURL = disk }
        if options.has("--ssd") {
            return say("--ssd image caching has been removed. Use --pv-disk <image> for a PV SSD.")
        }
        if options.has("--pv-disk") {
            guard let path = options.value("--pv-disk"), !path.hasPrefix("--") else {
                return say("--pv-disk requires a path")
            }
            ssdURL = URL(fileURLWithPath: path)
            ssdReadOnly = options.has("--pv-read-only")
        }
        ssdBootstrapURL = options.file("--ssd-bootstrap")
        if let startup = options.value("--startup") {
            guard startup == "hd" || startup == "ssd" else {
                return say("--startup requires hd or ssd")
            }
            startupSSD = startup == "ssd"
        }
        if let disc = options.file("--cd") { cdURL = disc }
        if let disk = options.file("--floppy") { floppyURL = disk }
        cdDrive = !options.has("--no-cd-drive")
        floppyLocked = options.has("--floppy-locked")
        soundOn = !options.has("--no-sound")
        atcSoundFix = !options.has("--no-atc-fix")
        networkOn = !options.has("--no-network")
        if let speed = options.number("--network-speed"), Ethernet.speeds.contains(speed) { networkSpeed = speed }
        if let speed = options.number("--super-charger", "--super-turbo").flatMap(MachineSpeed.init(rawValue:)) {
            superCharger = speed
        }
        switch options.value("--i860")?.lowercased() {
        case "xp": i860Model = .xp
        case "xr": i860Model = .xr
        default: break
        }
        if let board = options.file("--dimension") { dimensionURL = board }
        screenSizeChoice = ScreenSize.all.first { $0.option == options.value("--screen") } ?? .standard
        if rom != nil { start() }
    }

    // MARK: - Setup as a value

    var setup: MachineSetup {
        get {
            MachineSetup(model: model, machine: machine, rom: romURL?.path, dimension: dimensionURL?.path,
                         screen: screenSizeChoice, hardDisk: hardDiskURL?.path, cd: cdURL?.path,
                         floppy: floppyURL?.path, floppyLocked: floppyLocked, realSpeed: limitsSpeed,
                         cdDrive: cdDrive, network: networkOn, sound: soundOn, display: screen,
                         atcSoundFix: atcSoundFix ? nil : false,
                         networkSpeed: networkSpeed == 10 ? nil : networkSpeed,
                         superCharger: superCharger == .normal ? nil : superCharger.rawValue,
                         i860XP: i860Model == .xp ? true : nil,
                         ssd: ssdURL?.path, ssdReadOnly: ssdReadOnly ? true : nil,
                         startupSSD: startupSSD ? true : nil, ssdBootstrap: ssdBootstrapURL?.path,
                         verboseBoot: verboseBoot ? nil : false)
        }
        set {
            let file = { (path: String?) in path.map { URL(fileURLWithPath: $0) } }
            restoring = true
            model = newValue.model
            machine = newValue.machine
            romURL = file(newValue.rom)
            dimensionURL = file(newValue.dimension)
            screenSizeChoice = ScreenSize.all.contains(newValue.screen) ? newValue.screen : .standard
            hardDiskURL = file(newValue.hardDisk)
            ssdURL = file(newValue.ssd)
            ssdReadOnly = newValue.ssdReadOnly == true
            startupSSD = newValue.startupSSD == true
            ssdBootstrapURL = file(newValue.ssdBootstrap)
            cdURL = file(newValue.cd)
            floppyURL = file(newValue.floppy)
            floppyLocked = newValue.floppyLocked && floppyURL != nil
            limitsSpeed = newValue.realSpeed
            cdDrive = newValue.cdDrive
            networkOn = newValue.network
            soundOn = newValue.sound
            screen = newValue.display
            atcSoundFix = newValue.atcSoundFix ?? true
            networkSpeed = newValue.networkSpeed.flatMap { Ethernet.speeds.contains($0) ? $0 : nil } ?? 10
            superCharger = newValue.superCharger.flatMap(MachineSpeed.init(rawValue:)) ?? .normal
            verboseBoot = newValue.verboseBoot ?? true
            i860Model = newValue.i860XP == true ? .xp : .xr
            restoring = false
            if validateSSDPairForSaving() { remember() }
        }
    }

    /// Standalone PV disks remain usable without an SSD-startup bootstrap.
    func validateSSDPairForSaving() -> Bool {
        guard startupSSD || ssdBootstrapURL != nil else { return true }
        guard let problem = ssdPairProblem else { return true }
        say("SSD pair needs attention: " + problem)
        return false
    }

    private func remember() {
        guard remembers, !restoring else { return }
        if startupSSD || ssdBootstrapURL != nil, ssdPairProblem != nil { return }
        store?.last = SavedMachine(name: savedName ?? "", setup: setup)
    }

    /// Another screen size is only for a 68040.
    func takes(_ size: ScreenSize) -> Bool { size == .standard || model == .m68040 }

    var screenSizeAtStart: ScreenSize { takes(screenSizeChoice) ? screenSizeChoice : .standard }

    func name(of url: URL?) -> String? { SessionDiskActions.name(of: url) }

    /// A disc in a drive of this Mac goes by its own name.
    var cdName: String? {
        hostDiscs.first { $0.url == cdURL }?.name ?? name(of: cdURL)
    }

    func url(in drive: NeXTMachine.Drive) -> URL? {
        switch drive {
        case .cdROM: cdURL
        case .floppy: floppyURL
        }
    }

    // MARK: - The guest view

    func attach(_ view: GuestView) {
        self.view = view
        view.onInput = { [weak self] input in self?.emulator?.send(input) }
        view.onCaptureChange = { [weak self] captured in self?.mouseCaptured = captured }
        view.onScaleChange = { [weak self] scale in
            DispatchQueue.main.async { self?.windowScale = scale }
        }
        view.screen = showing.board ? built.boardScreen : built.screen
        guard watchTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                self.displayWatch.watch(renderer: self.renderer, emulator: self.emulator, view: self.view,
                                        shownFrame: self.showing.frame, running: self.running)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    func setWindowScale(_ percent: Int) { view?.setScale(percent) }
    func windowFits(_ percent: Int) -> Bool { view?.fits(percent) ?? false }

    // MARK: - Disks

    func selectSSDImage(_ url: URL, bootstrap: Bool) {
        let folder = url.deletingLastPathComponent()
        let ssd = folder.appendingPathComponent("ssd.img")
        let boot = folder.appendingPathComponent("bootstrap.img")
        let conventional = ["ssd.img", "bootstrap.img"].contains(url.lastPathComponent)
        restoring = true
        if conventional {
            ssdURL = FileManager.default.fileExists(atPath: ssd.path) ? ssd : nil
            ssdBootstrapURL = FileManager.default.fileExists(atPath: boot.path) ? boot : nil
        } else if bootstrap {
            ssdBootstrapURL = url
            ssdURL = FileManager.default.fileExists(atPath: ssd.path) ? ssd : nil
        } else {
            ssdURL = url
            ssdBootstrapURL = FileManager.default.fileExists(atPath: boot.path) ? boot : nil
        }
        restoring = false
        remember()
        say(ssdPairProblem ?? "SSD and bootstrap selected from \(folder.path). Applies on the next Start.")
    }

    var ssdPairProblem: String? {
        guard let ssdURL, let ssdBootstrapURL else {
            return "SSD startup needs ssd.img and bootstrap.img together in the same folder. Choose either file in the SSD menu."
        }
        let ssd = ssdURL.resolvingSymlinksInPath().standardizedFileURL
        let boot = ssdBootstrapURL.resolvingSymlinksInPath().standardizedFileURL
        guard ssd != boot else { return "SSD and bootstrap must be separate files, not the same image." }
        guard ssd.lastPathComponent != "bootstrap.img", boot.lastPathComponent != "ssd.img" else {
            return "SSD and bootstrap are reversed. Select ssd.img as SSD and bootstrap.img as Bootstrap."
        }
        guard ssd.deletingLastPathComponent() == boot.deletingLastPathComponent() else {
            return "SSD and bootstrap are from different folders. Choose a matching pair from one conversion folder."
        }
        do {
            let files = try [ssd, boot].map { try FileManager.default.attributesOfItem(atPath: $0.path) }
            guard files.allSatisfy({ $0[.type] as? FileAttributeType == .typeRegular && ($0[.size] as? NSNumber)?.int64Value ?? 0 > 0 }) else {
                return "SSD and bootstrap must be nonempty regular image files."
            }
            if let first = files[0][.systemFileNumber] as? NSNumber,
               let second = files[1][.systemFileNumber] as? NSNumber,
               first == second, files[0][.systemNumber] as? NSNumber == files[1][.systemNumber] as? NSNumber {
                return "SSD and bootstrap must be separate files, not hard links to the same image."
            }
        } catch {
            return "Could not read the SSD pair: \(error.localizedDescription)"
        }
        if ssdReadOnly || !FileManager.default.isWritableFile(atPath: ssd.path) {
            return "SSD startup needs a writable SSD. Turn off Read Only and check file permissions."
        }
        return nil
    }

    func choose(_ title: String, in folder: String) -> URL? { SessionDiskActions.choose(title, in: folder) }

    func newBlankHardDisk() { SessionDiskActions.newBlankHardDisk(session: self) }

    func createBootableOpenStepCD() {
        SessionDiskActions.createBootableOpenStepCD(session: self) { [weak self] busy in self?.creatingDiskImage = busy }
    }

    func insertBlankFloppy(bytes: Int) {
        SessionDiskActions.insertBlankFloppy(bytes: bytes, session: self) { say($0) }
    }

    /// nil ejects. A disc the guest is using stays until the guest lets it go.
    func insert(_ url: URL?, in drive: NeXTMachine.Drive, locked: Bool = false) {
        if drive == .cdROM {
            refresh()
            if url == cdURL { return }
            let inUse = cdURL != nil && hasMachine && hasCDDrive
            if inUse, emulator?.latest().failure != Self.poweredDown {
                return say("Eject the CD-ROM inside the guest first (Workspace: Disk > Eject). "
                           + "MacXT will keep the disc attached until the guest ejects it.")
            }
        }
        do {
            let medium = try url.map { try SessionDiskActions.media(at: $0, for: drive, locked: locked) }
            switch drive {
            case .cdROM:
                cdURL = url
            case .floppy:
                floppyURL = url
                floppyLocked = locked && url != nil
            }
            emulator?.insert(medium, in: drive)
            let waits = drive == .cdROM && url != nil && hasMachine && !hasCDDrive
            say(waits ? "The disc will be in the CD-ROM drive after the next Start: this machine was started without the drive" : nil)
        } catch {
            say("Could not insert \(url?.lastPathComponent ?? ""): \(error)")
        }
    }

    // MARK: - The machine

    static let firstAidNotice = "Disk first aid"
    @Published private(set) var checkingDisk = false

    func start() {
        guard !checkingDisk else { return }
        guard model == .m68040 else {
            say("Could not start: MacXT supports only 68040 machines. Choose a supported machine from the Machine menu.")
            return report(ownNotice ?? "")
        }
        guard let romURL else { return }
        if startupSSD, let problem = ssdPairProblem {
            return say("Could not start: " + problem)
        }
        switchOff()

        let needed = [romURL, startupDiskURL, ssdURL, cdURL, floppyURL, dimensionURL].compactMap { $0 }
        if let gone = needed.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            return say("Could not start: \(gone.path) is missing")
        }
        guard let hardDiskURL = startupDiskURL else { return finishStart(rom: romURL) }
        let requestedSetup = setup
        checkingDisk = true
        say(Self.firstAidNotice)
        Task { [weak self] in
            do {
                let backup = try await Task.detached(priority: .userInitiated) {
                    try DiskFirstAid.prepare(hardDiskURL)
                }.value
                guard let self else { return }
                self.checkingDisk = false
                guard self.setup == requestedSetup else {
                    return self.say("First aid finished, but the machine setup changed. Press Start again.")
                }
                self.say(nil)
                if let backup { DiagnosticLog.shared.write("Disk first aid backup: \(backup.path)") }
                self.finishStart(rom: romURL)
            } catch {
                guard let self else { return }
                self.checkingDisk = false
                self.say("Could not start: \(error.localizedDescription)")
                self.report(self.ownNotice ?? "")
            }
        }
    }

    private func finishStart(rom romURL: URL) {
        do {
            let machine = try build(rom: romURL)
            built = Built(color: machine.bus.color, turbo: machine.bus.turbo, screen: machine.bus.screen,
                          boardScreen: machine.bus.dimension?.board.screen ?? .standard)
            view?.screen = built.screen
            showing = Showing()
            heardEjections = [:]

            // From `start` on the machine belongs to the emulation thread.
            let withDrive = machine.hasMedia(in: .cdROM) != nil
            let emulator = Emulator(machine: machine, hideStartupVideo: true)
            emulator.limitsSpeed = limitsSpeed
            emulator.sound.isMuted = !soundOn
            emulator.start()
            self.emulator = emulator
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "A NeXT machine is running")
            hasCDDrive = withDrive
            player = SoundPlayer(buffer: emulator.sound)
            running = true
            hasMachine = true
            startedVolume = startupSSD ? "Started: SSD via bootstrap (root unverified)" : "Started: HD (root unverified)"
            report("Started \(romURL.lastPathComponent)")
        } catch {
            say("Could not start: \(error)")
            report(ownNotice ?? "")
        }
    }

    /// The machine the setup describes, with its disks in and its network attached.
    private func build(rom: URL) throws -> NeXTMachine {
        var targets: [Int: SCSITarget] = [:]
        if let hardDiskURL = startupDiskURL {
            targets[0] = try SCSITarget(writableDisk: hardDiskURL, backend: .standard)
        }
        if cdDrive || cdURL != nil {
            let disc = try cdURL.map { try SessionDiskActions.media(at: $0, for: .cdROM) }
            targets[targets.count] = try SCSITarget(cdROMDrive: disc)
        }
        let now = Int(Date().timeIntervalSince1970)
        for id in targets.keys { targets[id]?.clockTime = now }

        let board = try dimensionURL.map { try Data(contentsOf: $0) }
        let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: model, machine: self.machine,
                                      screen: board == nil ? screenSizeAtStart : .standard,
                                      scsiTargets: targets, dimensionROM: board,
                                      dimensionScreen: screenSizeAtStart, floppyDrive: true, speed: superCharger)
        machine.bus.pvBlock = try ssdURL.map { try PVBlockDevice(url: $0, writable: !ssdReadOnly) }
        machine.bus.verboseBoot = verboseBoot
        machineSuperCharger = machine.bus.speed
        machine.bootROMAtNormalSpeed = true
        machine.bus.dimension?.cpu.reset(model: i860Model)
        if let floppyURL {
            try machine.insert(SessionDiskActions.media(at: floppyURL, for: .floppy, locked: floppyLocked), in: .floppy)
        }
        machine.bus.atcFrameCountsEnabled = atcSoundFix

        if networkOn {
            let gateway = UserNetwork()
            machine.bus.networkSpeed = networkSpeed
            machine.bus.network = gateway
            let facts = SystemInfoReport(machine: machine)
            gateway.addService(port: WebBrowserProtocol.port) { WebBrowserService() }
            gateway.addService(port: SystemInfoReport.port) { SystemInfoService(report: facts) }
            gateway.addService(port: SystemInfoReport.clipboardPort) { SystemInfoClipboardService(report: facts) }
            gateway.addService(port: PostScriptPrintService.port) { PostScriptPrintService() }
            gateway.addService(port: RawPostScriptPrintService.port) { RawPostScriptPrintService() }
            network = gateway
        }
        return machine
    }

    /// Ends the running machine, if there is one, and everything that served it.
    private func switchOff() {
        emulator?.stop()
        emulator = nil
        renderer?.clearVideo()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        player?.stop()
        player = nil
        network?.stop()
        network = nil
        running = false
        hasMachine = false
        hasCDDrive = false
        startedVolume = "Not started"
        say(nil)
    }

    func togglePause() {
        guard let emulator else { return }
        emulator.isPaused.toggle()
        running = !emulator.isPaused
    }

    func reset() { emulator?.reset() }

    // MARK: - Every display refresh

    func refresh() {
        guard let emulator else { return }
        let latest = emulator.latest()
        show(latest)
        player?.service()

        for (drive, count) in latest.ejections where heardEjections[drive] != count {
            heardEjections[drive] = count
            switch drive {
            case .cdROM:
                cdURL = nil
                ownNotice = nil
            case .floppy:
                floppyURL = nil
                floppyLocked = false
            }
        }

        let words = Self.notice(of: latest) ?? ownNotice
            ?? renderer?.failure.map { "The picture cannot be drawn: \($0)" }
        if words != notice { notice = words }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - statusAt >= 1 else { return }
        statusAt = now
        let state = latest.failure.map { "Halted: \($0)" } ?? (running ? "Running" : "Paused")
        var line = String(format: "%@ | %d million instructions | PC $%08X",
                          state, latest.instructions / 1_000_000, latest.programCounter)
        let sound = emulator.sound.tally
        if sound.missing > 0 || sound.dropped > 0 {
            line += " | sound: \(sound.missing) frames late, \(sound.dropped) dropped"
        }
        if line != status { report(line) }
    }

    /// What the machine itself has to tell the user.
    private static func notice(of latest: Emulator.Snapshot) -> String? {
        if let failure = latest.failure {
            return failure == poweredDown ? "Safe to quit MacXT" : "Halted: \(failure)"
        }
        return latest.shuttingDown ? shutdownNotice : nil
    }

    /// Hands a new picture to the display: the board's when it is the one to show.
    private func show(_ latest: Emulator.Snapshot) {
        let wantsBoard = screen == .dimension || screen == .automatic && latest.dimensionIsLatest
        let board = wantsBoard ? latest.dimension : nil
        guard latest.frame != showing.frame || (board != nil) != showing.board else { return }
        showing = Showing(frame: latest.frame, board: board != nil)
        let size = board != nil ? built.boardScreen : built.screen
        if let board {
            renderer?.upload(board: board, enabled: latest.dimensionEnabled, screen: size)
        } else {
            renderer?.upload(video: latest.video, color: built.color, turbo: built.turbo, screen: size)
        }
        if let view, view.screen != size { view.screen = size }
    }

    // MARK: - Notices and the status log

    private func say(_ words: String?) {
        ownNotice = words
        notice = words
    }

    private func report(_ line: String) {
        status = line
        if logsStatus { DiagnosticLog.shared.write(line) }
    }
}
