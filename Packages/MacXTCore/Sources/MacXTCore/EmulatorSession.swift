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
import GuestScreen
import i860Xp
import LANBridge
import M68K
import MacXTMachine
import MB8795Ethernet
import MC68HC68T1Clock
import MetalKit
import N11Clock
import NVStore
import NeXTdimension
import PostScriptPrinting
import SharedClipboard
import SharedFolder
import PVBlock
import SCSITargetKit
import StartupDisk
import SwiftUI
import SystemInfoHost
import UserModeNetwork

@MainActor
final class EmulatorSession: ObservableObject {
    typealias Screen = SessionScreen

    static let shutdownNotice = "Please wait for system shutdown"
    static let toolsDisk = SessionDiskActions.toolsDisk
    /// What the machine halts with when the guest switches the power off.
    static let poweredDown = String(describing: RTCSerial.Unsupported.powerDown)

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

        /// Whether some `--cpu` names a processor MacXT does not have.
        var refusesCPU: Bool {
            words.indices.contains { words[$0] == "--cpu" && CPUModel(rawValue: value(at: $0 + 1) ?? "") == nil }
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
    /// The first second of a start-up is not shown: the display stays black until then.
    private static let startupBlackout = 1.0
    private var blackoutEnds = 0.0

    // MARK: - The setup (every change is remembered)

    @Published var model: CPUModel = .m68040 { didSet { remember() } }

    /// Each kind of board has its own ROM: another kind brings its ROM along.
    @Published var machine: MachineType = .cube {
        didSet {
            if !restoring, machine.romKind != oldValue.romKind { romURL = roms[machine.romKind] }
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
    /// The volume the next Start starts from (StartupDisk, MacXTPlus).
    @Published var startup = StartupDisk.hd { didSet { remember() } }
    var startupSSD: Bool {
        get { startup == .ssd }
        set { startup = newValue ? .ssd : .hd }
    }
    @Published private(set) var startedVolume = "Not started"
    /// The SSD is its own startup disk: its kernel has the PV driver, and the ROM, the kernel's first
    /// steps and the raw device reach the same image by SCSI.
    var startupDiskURL: URL? { startupSSD ? ssdURL : hardDiskURL }
    @Published private(set) var cdURL: URL? { didSet { remember() } }
    @Published var cdDrive = true { didSet { remember() } }
    @Published private(set) var floppyURL: URL? { didSet { remember() } }
    @Published private(set) var floppyLocked = false { didSet { remember() } }
    @Published private(set) var opticalURL: URL? { didSet { remember() } }
    @Published private(set) var opticalLocked = false { didSet { remember() } }
    /// The NeXTcube has its optical disk drive, also without a disk in it.
    @Published var opticalDrive = false { didSet { remember() } }
    /// Whether the next Start builds the drive in.
    var fitsOpticalDrive: Bool { machine == .cube && (opticalDrive || opticalURL != nil) }
    @Published var networkOn = true { didSet { remember() } }
    /// Megabits a second.
    @Published var networkSpeed = 10 { didSet { remember() } }
    @Published var verboseBoot = true { didSet { remember() } }
    /// Keeps the NVRAM between runs: loaded at Start, written when the machine is switched off.
    @Published var nvramURL: URL? { didSet { remember() } }
    /// A Mac interface to bridge the Ethernet onto instead of the private network.
    @Published var bridgeInterface: String? { didSet { remember() } }
    /// Ports of the Mac that lead to the guest on the private network.
    @Published var forwardedPorts: [ForwardedPort] = [] { didSet { remember() } }
    /// The boot command, kernel arguments included (BootCommand); empty: the Startup menu decides.
    @Published var bootCommand = "" { didSet { remember() } }
    /// Legacy saved model choice; every value now selects XP.
    @Published var i860Choice: i860XpModel? { didSet { remember() } }
    /// XP is the sole NeXTdimension processor.
    var i860Model: i860XpModel {
        get { .n11 }
        set { i860Choice = newValue }
    }

    var i860Megahertz: Int { model == .m68060 ? (machine.isTurbo ? 66 : 50) : (machine.isTurbo ? 33 : 25) }

    /// The guest may record from the Mac's microphone, which is open only while it does.
    @Published var microphoneOn = true {
        didSet {
            microphone?.allow(microphoneOn)
            remember()
        }
    }

    /// Where the NeXT's print jobs go; nil: the usual place. Takes effect with the next job.
    @Published var printing: PrintDestination? {
        didSet {
            printer?.destination = printing ?? .usual
            remember()
        }
    }

    /// The folder NeXTSTEP finds as /Net/mac/Shared; nil: none. It takes effect at once, also while the NeXT runs.
    @Published var sharedFolder: URL? {
        didSet {
            shared?.folder = sharedFolder
            remember()
        }
    }
    /// What is copied on the Mac and in the guest, if its SharedClipboard program runs, is one and the same.
    @Published var clipboardOn = true {
        didSet {
            clipboard?.isOn = clipboardOn
            remember()
        }
    }
    /// Another than the user's, for tests.
    var macClipboard = NSPasteboard.general
    @Published var sharedReadOnly = false {
        didSet {
            shared?.isReadOnly = sharedReadOnly
            remember()
        }
    }

    @Published var soundOn = true {
        didSet {
            emulator?.sound.isMuted = !soundOn
            remember()
        }
    }

    @Published var atcSoundFix = true { didSet { remember() } }

    /// `--dsp56003`: the DSP runs in the DSP56003's native mode. Not kept with the machine.
    private var nativeDSP56003 = false

    /// Boot > Compiled 68040 Code (JIT), or `--jit`: the 68040 runs compiled blocks (M68K
    /// `MC68040BlockCache`, Documentation/JIT.md); the result is the same as interpreting. Applies at the
    /// next Start and is kept with the machine. Off by default.
    @Published var compiledCode = false { didSet { remember() } }

    /// Boot > Efficiency, or `--efficiency off|060|all`: which processors pass over the guest's
    /// wait loops as device time, where that leaves the guest exactly as running them would.
    /// Applies at the next Start and is kept with the machine. The 68060 only by default.
    @Published var efficiency = EfficiencyMode.mc68060 { didSet { remember() } }

    /// Whether this Mac can run compiled code at all (Apple silicon only).
    static let compiledCodeAvailable: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()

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
    @Published private(set) var hasOpticalDrive = false
    @Published private(set) var hasMachine = false
    @Published private(set) var notice: String?
    @Published private(set) var mouseCaptured = false
    @Published private(set) var windowScale: Int?
    @Published private(set) var creatingDiskImage = false
    @Published private(set) var hostDiscs = HostDisc.inserted()

    let store: MachineStore?
    /// Whether the setup is kept for the next launch.
    let remembers: Bool
    let renderer: MetalDisplay?

    var hasNetwork: Bool { network != nil }

    /// Set while a whole setup is being copied in, so that nothing is remembered half-way.
    private var restoring = false

    private(set) var emulator: Emulator?
    private var player: SoundPlayer?
    private var microphone: Microphone?
    private var printer: GuestPrinter?
    private var shared: SharedFolder?
    private var clipboard: ClipboardExchange?
    private var network: UserNetwork?
    private var bridge: BPFLink?
    /// Why one of the forwarded ports is not there, although the machine runs.
    private var portProblem: String?
    /// Where the running machine's NVRAM goes: at switch-off, at the guest's power-down, at quit.
    private var nvramTarget: URL?
    private var savedNVRAM: [UInt8] = []
    private var activity: (any NSObjectProtocol)?
    private weak var view: GuestView?

    private var built = Built()
    private var showing = Showing()
    private var heardEjections: [NeXTMachine.Drive: Int] = [:]
    /// What the session itself has to say (media, starting), under anything the machine says.
    private var ownNotice: String?
    private var status = "Choose a machine and disk images, then Start."
    private var statusAt = 0.0

    /// Drive lights: a drive is lit while its medium has been read or written since the last look.
    enum DriveLight: String, CaseIterable { case hd = "HD", cd = "CD", floppy = "FD", optical = "OD" }
    @Published private(set) var litDrives: Set<DriveLight> = []
    private var lightMedia: [DriveLight: Media] = [:]
    private var lightCounts: [DriveLight: Int] = [:]
    private var lightsAt = 0.0
    private var displayWatch = SessionDisplayWatch()

    /// Every session there is: quitting ends them all.
    static let all = NSHashTable<EmulatorSession>.weakObjects()
    /// What waits for the guest to switch the machine off (SwitchingOff.swift).
    var waiting: Waiting?
    /// Asks the user, and does what an errand was about; replaced in tests.
    var askBeforeEnding: @MainActor (Errand) -> Answer = EmulatorSession.ask
    var quit: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    lazy var closeWindow: () -> Void = { [weak self] in self?.view?.window?.close() }
    private var watchTimer: Timer?
    private var isClosed = false

    // MARK: - Opening

    init(store: MachineStore? = nil, arguments: [String] = CommandLine.arguments) {
        let options = Options(words: arguments)
        self.store = store
        defer { Self.all.add(self) }
        remembers = store != nil && !options.scripted
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw DisplayError.resource("no Metal device") }
            renderer = try MetalDisplay(device: device)
        } catch {
            renderer = nil
            status = "Metal initialization failed: \(error)"
        }
        renderer?.onRefresh = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, let bytes = self.emulator?.latest().clockRAM { self.saveNVRAM(bytes) }
            }
        }
        open(options)
    }

    /// The emulation thread would go on without its session, with the disks still taken. A closed
    /// window has seen to that before (`windowClosed`): SwiftUI may keep its session for long.
    deinit { emulator?.stop() }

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
            return say("MacXT supports 68040 and 68060 machines; --cpu requires 68040 or 68060.")
        }
        if let named = options.value("--cpu").flatMap(CPUModel.init(rawValue:)) { model = named }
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
        if let option = options.value("--startup") {
            guard let disk = StartupDisk(option: option) else {
                return say("--startup requires hd, ssd, cd (or iso) or floppy")
            }
            startup = disk
        }
        if let disc = options.file("--cd") { cdURL = disc }
        if let disk = options.file("--floppy") { floppyURL = disk }
        if let disk = options.file("--optical") { opticalURL = disk }
        opticalLocked = options.has("--optical-locked")
        opticalDrive = options.has("--optical-drive")
        cdDrive = !options.has("--no-cd-drive")
        floppyLocked = options.has("--floppy-locked")
        soundOn = !options.has("--no-sound")
        microphoneOn = !options.has("--no-microphone")
        printing = options.value("--printer").map(PrintDestination.printer)
            ?? options.value("--print-folder").map { .folder(URL(fileURLWithPath: $0, isDirectory: true)) }
        if options.has("--share") {
            switch Self.folderToShare(options.value("--share")) {
            case let .success(folder): sharedFolder = folder
            case let .failure(refusal): return say(refusal.words)
            }
        }
        sharedReadOnly = options.has("--share-read-only")
        clipboardOn = !options.has("--no-clipboard")
        atcSoundFix = !options.has("--no-atc-fix")
        nativeDSP56003 = options.has("--dsp56003")
        compiledCode = options.has("--jit")
        if let mode = options.value("--efficiency").flatMap(EfficiencyMode.init(rawValue:)) { efficiency = mode }
        networkOn = !options.has("--no-network")
        if let speed = options.number("--network-speed"), Ethernet.speeds.contains(speed) { networkSpeed = speed }
        if options.has("--i860"), options.value("--i860")?.lowercased() != "xp" {
            return say("--i860 supports only xp. The clock follows the CPU setting.")
        }
        if options.has("--i860") { i860Choice = .n11 }
        if let board = options.file("--dimension") { dimensionURL = board }
        if let file = options.value("--nvram"), !file.hasPrefix("--") { nvramURL = URL(fileURLWithPath: file) }
        if let interface = options.value("--bridge"), !interface.hasPrefix("--") { bridgeInterface = interface }
        if options.has("--forward-port") {
            guard let ports = ForwardedPort.list(options.value("--forward-port") ?? ""), !ports.isEmpty else {
                return say("--forward-port: " + ForwardedPort.help)
            }
            forwardedPorts = ports
        }
        if let command = options.value("--boot-command") {
            if let problem = BootCommand.problem(command) { return say("--boot-command: " + problem) }
            bootCommand = command
        }
        screenSizeChoice = ScreenSize.all.first { $0.option == options.value("--screen") } ?? .standard
        if rom != nil { start() }
    }

    // MARK: - Setup as a value

    var setup: MachineSetup {
        get {
            MachineSetup(model: model, machine: machine, rom: romURL?.path, dimension: dimensionURL?.path,
                         screen: screenSizeChoice, hardDisk: hardDiskURL?.path, cd: cdURL?.path,
                         floppy: floppyURL?.path, floppyLocked: floppyLocked,
                         cdDrive: cdDrive, network: networkOn, sound: soundOn, display: screen,
                         atcSoundFix: atcSoundFix ? nil : false,
                         networkSpeed: networkSpeed == 10 ? nil : networkSpeed,
                         n11: i860Choice.map { $0 == .n11 },
                         ssd: ssdURL?.path, ssdReadOnly: ssdReadOnly ? true : nil,
                         startupSSD: startupSSD ? true : nil,
                         verboseBoot: verboseBoot ? nil : false,
                         startup: startup == .cd || startup == .floppy ? startup : nil,
                         nvram: nvramURL?.path, bridge: bridgeInterface,
                         bootCommand: bootCommand.isEmpty ? nil : bootCommand,
                         jit: compiledCode ? true : nil,
                         efficiency: efficiency == .mc68060 ? nil : efficiency.rawValue,
                         forwardedPorts: forwardedPorts.isEmpty ? nil : forwardedPorts.map(\.description).joined(separator: " "),
                         printing: printing?.rawValue, shared: sharedFolder?.path, sharedReadOnly: sharedReadOnly ? true : nil,
                         clipboard: clipboardOn ? nil : false, microphone: microphoneOn ? nil : false,
                         optical: opticalURL?.path, opticalLocked: opticalLocked ? true : nil,
                         opticalDrive: opticalDrive ? true : nil)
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
            startup = newValue.startup ?? (newValue.startupSSD == true ? .ssd : .hd)
            cdURL = file(newValue.cd)
            floppyURL = file(newValue.floppy)
            floppyLocked = newValue.floppyLocked && floppyURL != nil
            opticalURL = file(newValue.optical)
            opticalLocked = newValue.opticalLocked == true && opticalURL != nil
            opticalDrive = newValue.opticalDrive == true
            cdDrive = newValue.cdDrive
            networkOn = newValue.network
            soundOn = newValue.sound
            microphoneOn = newValue.microphone ?? true
            printing = newValue.printing.flatMap(PrintDestination.init(rawValue:))
            sharedFolder = file(newValue.shared)
            sharedReadOnly = newValue.sharedReadOnly == true
            clipboardOn = newValue.clipboard ?? true
            screen = newValue.display
            atcSoundFix = newValue.atcSoundFix ?? true
            networkSpeed = newValue.networkSpeed.flatMap { Ethernet.speeds.contains($0) ? $0 : nil } ?? 10
            verboseBoot = newValue.verboseBoot ?? true
            nvramURL = file(newValue.nvram)
            bridgeInterface = newValue.bridge
            bootCommand = newValue.bootCommand.flatMap { BootCommand.problem($0) == nil ? $0 : nil } ?? ""
            i860Choice = newValue.n11.map { _ in .n11 }
            compiledCode = newValue.jit == true
            efficiency = newValue.efficiency.flatMap(EfficiencyMode.init(rawValue:)) ?? .mc68060
            forwardedPorts = newValue.forwardedPorts.flatMap(ForwardedPort.list) ?? []
            restoring = false
            if validateSSDForSaving() { remember() }
        }
    }

    func validateSSDForSaving() -> Bool {
        guard startupSSD, let problem = ssdProblem else { return true }
        say("The SSD needs attention: " + problem)
        return false
    }

    private func remember() {
        guard remembers, !restoring else { return }
        if startupSSD, ssdProblem != nil { return }
        store?.last = SavedMachine(name: savedName ?? "", setup: setup)
    }

    /// Another screen size is only for a 68040.
    func takes(_ size: ScreenSize) -> Bool { size == .standard || model.fits68040Board }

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
        case .optical: opticalURL
        }
    }

    // MARK: - The guest view

    func attach(_ view: GuestView) {
        self.view = view
        view.onInput = { [weak self] input in self?.emulator?.send(input) }
        view.guestPicture = { [weak self] in self?.renderer?.picture }
        view.guestIsPaused = { [weak self] in self?.emulator?.isPaused ?? false }
        view.onCaptureChange = { [weak self] captured in self?.mouseCaptured = captured }
        view.onScaleChange = { [weak self] scale in
            DispatchQueue.main.async { self?.windowScale = scale }
        }
        view.closeGuard.mayClose = { [weak self] in self?.mayEndMachine(for: .close) ?? true }
        view.onClipboard = { [weak self] in
            switch $0 {
            case .cameToFront: self?.clipboard?.cameToFront()
            case .left: self?.clipboard?.left()
            case .copyPressed: self?.clipboard?.copyPressed()
            }
        }
        view.closeGuard.closes = { [weak self] in self?.windowClosed() }
        isClosed = false
        view.screen = showing.board ? built.boardScreen : built.screen
        view.showsBoard = showing.board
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
        // While the display rests: the drive lights, the sound, the status and what else can wait a moment.
        let look = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { if self.renderer?.isResting.withLock({ $0 }) == true { self.refresh() } }
        }
        look.tolerance = 0.05
        RunLoop.main.add(look, forMode: .common)
    }

    func setWindowScale(_ percent: Int) { view?.setScale(percent) }
    func windowFits(_ percent: Int) -> Bool { view?.fits(percent) ?? false }

    // MARK: - Disks

    func selectSSDImage(_ url: URL) {
        ssdURL = SSDStart.image(for: url)
        say(startupSSD ? ssdProblem : nil)
    }

    var ssdProblem: String? { SSDStart.problem(ssd: ssdURL, readOnly: ssdReadOnly) }

    func choose(_ title: String, in folder: String) -> URL? { SessionDiskActions.choose(title, in: folder) }

    /// Asks for the boot command; an empty answer goes back to the Startup menu's choice.
    func chooseBootCommand() {
        let alert = NSAlert()
        alert.messageText = "Boot Command"
        alert.informativeText = "What the ROM boots, with kernel arguments: for example sd -s for single-user, or fd. At most \(BootCommand.longest) characters. Leave it empty to boot from the Startup menu's disk. Applies on the next Start."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = bootCommand
        field.placeholderString = "sd -s"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if let problem = BootCommand.problem(text) { return say(problem) }
        bootCommand = text
    }

    /// Asks for the ports of the Mac that lead to the guest; an empty answer: none.
    func chooseForwardedPorts() {
        let alert = NSAlert()
        alert.messageText = "Forwarded Ports"
        alert.informativeText = "Ports of this Mac that lead to the NeXT, each as Mac port:NeXT port. With 8023:23, nc -t 127.0.0.1 8023 in Terminal logs in to the NeXT; 8021:21 is for files, with ftp://127.0.0.1:8021. Other computers cannot use them. Leave it empty for none. Applies on the next Start."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = forwardedPorts.map(\.description).joined(separator: " ")
        field.placeholderString = "8023:23 8021:21"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let ports = ForwardedPort.list(field.stringValue) else { return say("Forwarded Ports: " + ForwardedPort.help) }
        forwardedPorts = ports
    }

    /// Asks for the folder that keeps what the NeXT prints.
    func choosePrintFolder() {
        let panel = NSOpenPanel()
        (panel.title, panel.message) = ("Print to Folder", "Choose the folder for what the NeXT prints")
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        if panel.runModal() == .OK, let folder = panel.url { printing = .folder(folder) }
    }

    /// The folder with the printed files, if they go to one.
    var printFolder: URL? {
        if case let .folder(folder) = printing ?? .usual { folder } else { nil }
    }

    /// The folder `--share` names, or what is wrong with it.
    static func folderToShare(_ path: String?) -> Result<URL, Windowless.Refusal> {
        var isFolder: ObjCBool = false
        guard let path, !path.hasPrefix("--") else { return .failure(.init(words: "--share requires a folder")) }
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return .failure(.init(words: "--share: there is no folder \(path)")) }
        return .success(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Asks for the folder the NeXT is to find.
    func chooseSharedFolder() {
        let panel = NSOpenPanel()
        (panel.title, panel.prompt) = ("Share a Folder", "Share")
        panel.message = "NeXTSTEP finds this folder as \(SharedFolder.guestPath). It may change and delete what is in it, unless it is read-only."
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.directoryURL = sharedFolder
        if panel.runModal() == .OK, let folder = panel.url { sharedFolder = folder }
    }

    /// A file to keep the NVRAM in: an existing one is used as it is, a new one is written at
    /// the next switch-off.
    func chooseNVRAMFile() {
        let panel = NSSavePanel()
        panel.title = "Keep this machine's NVRAM in a file"
        panel.nameFieldStringValue = (savedName.map { $0 + " " } ?? "") + "NVRAM.nvram"
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        nvramURL = url
        say("NVRAM will be kept in \(url.lastPathComponent). Applies on the next Start.")
    }

    func newBlankHardDisk() { SessionDiskActions.newBlankHardDisk(session: self) }

    func createBootableOpenStepCD() {
        SessionDiskActions.createBootableOpenStepCD(session: self) { [weak self] busy in self?.creatingDiskImage = busy }
    }

    func insertBlankOptical() { SessionDiskActions.insertBlankOptical(session: self) { say($0) } }

    func insertBlankFloppy(bytes: Int, hfs: Bool = false) {
        SessionDiskActions.insertBlankFloppy(bytes: bytes, hfs: hfs, session: self) { say($0) }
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
        if drive == .optical {
            refresh()
            if opticalURL != nil, hasMachine, hasOpticalDrive, emulator?.latest().failure != Self.poweredDown {
                return say("Eject the optical disk inside the guest first (Workspace: Disk > Eject).")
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
            case .optical:
                opticalURL = url
                opticalLocked = locked && url != nil
            }
            emulator?.insert(medium, in: drive)
            lightMedia[Self.light(of: drive)] = medium
            if drive == .optical, url != nil {
                return say(machine != .cube ? "Only the NeXTcube (not Turbo) has an optical disk drive"
                           : hasMachine && !hasOpticalDrive ? "The disk will be in the optical drive after the next Start: this machine was started without the drive" : nil)
            }
            let waits = drive == .cdROM && url != nil && hasMachine && !hasCDDrive
            say(waits ? "The disc will be in the CD-ROM drive after the next Start: this machine was started without the drive" : nil)
        } catch {
            say("Could not insert \(url?.lastPathComponent ?? ""): \(error)")
        }
    }

    private static func light(of drive: NeXTMachine.Drive) -> DriveLight {
        switch drive {
        case .cdROM: .cd
        case .floppy: .floppy
        case .optical: .optical
        }
    }

    // MARK: - The machine

    static let firstAidNotice = "Disk first aid"
    @Published private(set) var checkingDisk = false

    func start() {
        guard !checkingDisk else { return }
        guard model.fits68040Board else {
            say("Could not start: MacXT supports only 68040 machines. Choose a supported machine from the Machine menu.")
            return report(ownNotice ?? "")
        }
        guard let romURL else { return }
        if startupSSD, let problem = ssdProblem {
            return say("Could not start: " + problem)
        }
        if startup == .cd, cdURL == nil {
            return say("Could not start: CD-ROM startup needs a disc. Insert an .iso in the CD-ROM menu.")
        }
        if startup == .floppy, floppyURL == nil {
            return say("Could not start: floppy startup needs a disk. Insert one in the Floppy menu.")
        }
        switchOff()

        let needed = [romURL, startupDiskURL, ssdURL, cdURL, floppyURL, fitsOpticalDrive ? opticalURL : nil, dimensionURL].compactMap { $0 }
        if let gone = needed.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            return say("Could not start: \(gone.path) is missing")
        }
        // The SSD that is started from comes twice; first aid looks at each file once.
        let disks = [startupDiskURL, ssdReadOnly ? nil : ssdURL].compactMap { $0 }
        guard !disks.isEmpty else { return finishStart(rom: romURL) }
        let requestedSetup = setup
        checkingDisk = true
        say(Self.firstAidNotice)
        Task { [weak self] in
            do {
                let backups = try await Task.detached(priority: .userInitiated) {
                    var backups: [URL] = []
                    var checked = Set<URL>()
                    for disk in disks where checked.insert(disk.resolvingSymlinksInPath()).inserted {
                        if let backup = try DiskFirstAid.prepare(disk) { backups.append(backup) }
                    }
                    return backups
                }.value
                guard let self else { return }
                self.checkingDisk = false
                guard !self.isClosed else { return }
                guard self.setup == requestedSetup else {
                    return self.say("First aid finished, but the machine setup changed. Press Start again.")
                }
                self.say(nil)
                for backup in backups { DiagnosticLog.shared.write("Disk first aid backup: \(backup.path)") }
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
            built = Built(color: machine.color, turbo: machine.turbo, screen: machine.screen,
                          boardScreen: machine.dimension?.board.screen ?? .standard)
            view?.screen = built.screen
            showing = Showing()
            renderer?.clearVideo()
            blackoutEnds = ProcessInfo.processInfo.systemUptime + Self.startupBlackout
            heardEjections = [:]

            // From `start` on the machine belongs to the emulation thread.
            let withDrive = machine.hasMedia(in: .cdROM) != nil, withOptical = machine.hasMedia(in: .optical) != nil
            let microphone = Microphone(isAllowed: microphoneOn)
            machine.soundSource = microphone
            self.microphone = microphone
            let emulator = Emulator(machine: machine)
            emulator.sound.isMuted = !soundOn
            if let renderer {
                emulator.onNews = { [weak self, resting = renderer.isResting] in
                    guard resting.withLock({ $0 }) else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.news() } }
                }
            }
            emulator.start()
            self.emulator = emulator
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "A NeXT machine is running")
            hasCDDrive = withDrive
            hasOpticalDrive = withOptical
            player = SoundPlayer(buffer: emulator.sound)
            running = true
            hasMachine = true
            switch startup {
            case .hd: startedVolume = "Started: HD (root unverified)"
            case .ssd: startedVolume = "Started: SSD (root unverified)"
            case .cd: startedVolume = "Started: CD-ROM \(cdName ?? "") (root unverified)"
            case .floppy: startedVolume = "Started: floppy \(name(of: floppyURL) ?? "") (root unverified)"
            }
            report("Started \(romURL.lastPathComponent)")
            if let portProblem { say(portProblem) }
        } catch {
            say("Could not start: \(error)")
            report(ownNotice ?? "")
        }
    }

    /// The machine the setup describes, with its disks in and its network attached.
    private func build(rom: URL) throws -> NeXTMachine {
        var targets: [Int: SCSITarget] = [:]
        let ids = startup.scsiIDs(hardDisk: startupDiskURL != nil, cdROM: cdDrive || cdURL != nil)
        if let hardDiskURL = startupDiskURL, let id = ids.hardDisk {
            targets[id] = try SCSITarget(writableDisk: hardDiskURL)
        }
        if let id = ids.cdROM {
            let disc = try cdURL.map { try SessionDiskActions.media(at: $0, for: .cdROM) }
            targets[id] = try SCSITarget(cdROMDrive: disc)
        }
        lightMedia = [:]
        lightMedia[.hd] = ids.hardDisk.flatMap { targets[$0]?.currentMedia }
        lightMedia[.cd] = ids.cdROM.flatMap { targets[$0]?.currentMedia }
        let now = Int(Date().timeIntervalSince1970)
        for id in targets.keys { targets[id]?.clockTime = now }

        let board = try dimensionURL.map { try Data(contentsOf: $0) }
        let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: model, machine: self.machine,
                                      screen: board == nil ? screenSizeAtStart : .standard,
                                      scsiTargets: targets, dimensionROM: board,
                                      dimensionScreen: screenSizeAtStart, floppyDrive: true, opticalDrive: fitsOpticalDrive)
        machine.pvBlock = try ssdURL.map { try PVBlockDevice(url: $0, writable: !ssdReadOnly, locking: !startupSSD) }
        // A kept NVRAM comes first; the Boot menu still decides verbose or graphical, and the
        // Startup menu the boot drive only when it asks for the floppy or a CD-ROM (otherwise a
        // boot command the guest set is kept).
        let kept = nvramURL.flatMap { NVStore.load($0) }
        if let kept { machine.clockRAM = kept }
        machine.verboseBoot = verboseBoot
        if !bootCommand.isEmpty {
            machine.bootCommand = bootCommand
        } else if kept == nil || startup == .floppy || startup == .cd {
            machine.bootDrive = startup.bootDrive
        }
        nvramTarget = nvramURL
        savedNVRAM = kept ?? []
        if let board = machine.dimension { N11Clock.fit(board) }
        if let floppyURL {
            let disk = try SessionDiskActions.media(at: floppyURL, for: .floppy, locked: floppyLocked)
            try machine.insert(disk, in: .floppy)
            lightMedia[.floppy] = disk
        }
        if fitsOpticalDrive, let opticalURL {
            let disk = try SessionDiskActions.media(at: opticalURL, for: .optical, locked: opticalLocked)
            try machine.insert(disk, in: .optical)
            lightMedia[.optical] = disk
        }
        machine.atcFrameCountsEnabled = atcSoundFix
        machine.nativeDSP56003 = nativeDSP56003
        if compiledCode, Self.compiledCodeAvailable { machine.blocks = MC68040BlockCache() }
        machine.efficient = efficiency.applies(to: machine.model)

        if networkOn, let bridgeInterface {
            // Bridged: the guest is on the LAN with the address in its ROM; no gateway services.
            let romBytes = try Data(contentsOf: rom)
            let link = try BPFLink(interface: bridgeInterface, address: [UInt8](romBytes[8..<14]))
            machine.networkSpeed = networkSpeed
            machine.network = link
            bridge = link
        } else if networkOn {
            let gateway = UserNetwork()
            machine.networkSpeed = networkSpeed
            machine.network = gateway
            let facts = SystemInfoReport(machine: machine)
            gateway.addService(port: WebBrowserProtocol.port) { [weak self] in
                WebBrowserService(glass: { [weak self] in self?.view.flatMap { $0.takesPages ? $0 : nil } })
            }
            gateway.addService(port: SystemInfoReport.port) { SystemInfoService(report: facts) }
            gateway.addService(port: SystemInfoReport.clipboardPort) { SystemInfoClipboardService(report: facts) }
            let printer = GuestPrinter(printing ?? .usual) { [weak self] words in
                Task { @MainActor in self?.say(words) }
            }
            gateway.attach(printer)
            self.printer = printer
            let shared = SharedFolder(sharedFolder, isReadOnly: sharedReadOnly)
            gateway.attach(shared)
            self.shared = shared
            let guestClipboard = GuestClipboard()
            gateway.attach(guestClipboard)
            let clipboard = ClipboardExchange(guestClipboard, isOn: clipboardOn, board: macClipboard)
            if view?.window?.isKeyWindow == true { clipboard.cameToFront() }
            self.clipboard = clipboard
            network = gateway
            portProblem = nil
            for port in forwardedPorts {
                do { try gateway.forward(port) } catch { portProblem = error.localizedDescription }
            }
        }
        return machine
    }

    /// Ends the running machine, if there is one, and everything that served it.
    /// Its machine goes with the window, or it would run on unseen and keep the disks from the next one.
    func windowClosed() {
        isClosed = true
        switchOff()
    }

    private func switchOff() {
        if let bytes = emulator?.latest().clockRAM { saveNVRAM(bytes) }
        nvramTarget = nil
        emulator?.stop()
        emulator = nil
        lightMedia = [:]
        if !litDrives.isEmpty { litDrives = [] }
        renderer?.clearVideo()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        player?.stop()
        player = nil
        microphone?.end()
        microphone = nil
        network?.stop()
        network = nil
        printer = nil
        shared = nil
        clipboard = nil
        bridge?.stop()
        bridge = nil
        running = false
        hasMachine = false
        hasCDDrive = false
        hasOpticalDrive = false
        startedVolume = "Not started"
        waiting = nil
        say(nil)
    }

    /// Writes the running machine's NVRAM to its file, if it keeps one and the bytes changed.
    private func saveNVRAM(_ bytes: [UInt8]) {
        guard let nvramTarget, !bytes.isEmpty, bytes != savedNVRAM else { return }
        do {
            try NVStore.save(bytes, to: nvramTarget)
            savedNVRAM = bytes
        } catch {
            DiagnosticLog.shared.write("NVRAM not saved to \(nvramTarget.path): \(error.localizedDescription)")
        }
    }

    /// A guest that would be cut off.
    var guestIsAtWork: Bool {
        guard let latest = emulator?.latest() else { return false }
        return latest.failure == nil && latest.kernelRunning
    }

    func togglePause() {
        guard let emulator else { return }
        emulator.isPaused.toggle()
        running = !emulator.isPaused
    }

    func reset() {
        view?.removePages()
        emulator?.reset()
    }

    // MARK: - Every display refresh

    /// The guest has something new and the display rests: it is drawn now, not at the display's next refresh.
    private func news() {
        guard renderer?.isResting.withLock({ $0 }) == true else { return }
        renderer?.wake()
        view?.draw()
    }

    func refresh() {
        guard let emulator else { return }
        let latest = emulator.latest()
        if latest.failure == Self.poweredDown { saveNVRAM(latest.clockRAM) }
        seeToErrand(latest)
        show(latest)
        player?.service()

        for (drive, count) in latest.ejections where heardEjections[drive] != count {
            heardEjections[drive] = count
            switch drive {
            case .cdROM:
                cdURL = nil
                ownNotice = nil
                lightMedia[.cd] = nil
            case .floppy:
                floppyURL = nil
                floppyLocked = false
                lightMedia[.floppy] = nil
            case .optical:
                opticalURL = nil
                opticalLocked = false
                lightMedia[.optical] = nil
            }
        }
        watchDrives()

        let words = Self.notice(of: latest) ?? ownNotice
            ?? renderer?.failure.map { "The picture cannot be drawn: \($0)" }
            ?? microphone?.failure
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

    /// Ten looks a second at each drive's transfer count.
    private func watchDrives() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lightsAt >= 0.1 else { return }
        lightsAt = now
        var lit: Set<DriveLight> = []
        for light in DriveLight.allCases {
            let count = lightMedia[light]?.activity
            if let count, let before = lightCounts[light], count != before { lit.insert(light) }
            lightCounts[light] = count
        }
        if lit != litDrives { litDrives = lit }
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
        guard ProcessInfo.processInfo.systemUptime >= blackoutEnds else { return }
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
        view?.showsBoard = board != nil
    }

    // MARK: - Notices and the status log

    func say(_ words: String?) {
        ownNotice = words
        notice = words
    }

    private func report(_ line: String) {
        status = line
        if logsStatus { DiagnosticLog.shared.write(line) }
    }
}
