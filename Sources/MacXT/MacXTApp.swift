import AppKit
import MetalKit
import SwiftUI

@main
@MainActor
struct MacXTEntry {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        for index in args.indices where args[index] == "--cpu" {
            guard args.indices.contains(index + 1), args[index + 1] == "68040" else {
                print("MacXT supports only 68040 machines; --cpu requires 68040.")
                Foundation.exit(1)
            }
        }
        if args.contains("--web-host") { WebHostServer.run() }
        if let flag = args.firstIndex(of: "--probe-rom"), args.indices.contains(flag + 1) {
            var instructionLimit = 100_000
            if let index = args.firstIndex(of: "--probe-limit") {
                guard args.indices.contains(index + 1), let value = Int(args[index + 1]),
                      (1...100_000_000).contains(value) else {
                    print("--probe-limit must be an integer from 1 through 100000000")
                    Foundation.exit(1)
                }
                instructionLimit = value
            }
            let model = CPUModel.m68040
            let machineType = MachineType(color: args.contains("--color"), turbo: args.contains("--turbo"))
            let mediaFlags = args.indices.filter { args[$0] == "--scsi-disk" || args[$0] == "--scsi-cdrom" }
            guard mediaFlags.count <= 1 else {
                print("Specify only one of --scsi-disk or --scsi-cdrom (one target at ID 0)")
                Foundation.exit(1)
            }
            var target: SCSITarget?
            if let index = mediaFlags.first {
                guard args.indices.contains(index + 1), !args[index + 1].hasPrefix("--") else {
                    print("\(args[index]) requires an image path")
                    Foundation.exit(1)
                }
                let medium: SCSITarget.Medium = args[index] == "--scsi-disk" ? .disk : .cdROM
                do {
                    let loaded = try SCSITarget(url: URL(fileURLWithPath: args[index + 1]), medium: medium)
                    target = loaded
                    print("Read-only SCSI ID 0: \(medium == .disk ? "disk" : "CD-ROM"), \(loaded.blockCount) blocks of \(loaded.blockSize) bytes")
                } catch {
                    print("SCSI image load failed: \(error)")
                    Foundation.exit(1)
                }
            }
            let machine: NeXTMachine
            do {
                machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: args[flag + 1])), model: model,
                                         machine: machineType,
                                         scsiTargets: target.map { [0: $0] } ?? [:])
            } catch {
                print("ROM load failed: \(error)")
                Foundation.exit(1)
            }
            print(String(format: "ROM loaded, CPU %@, reset PC=$%08X", model.rawValue, machine.cpu.programCounter))
            var recentPCs: [UInt32] = []
            func printTrace() {
                print("Last attempted instruction PCs: " + recentPCs.map {
                    String(format: "$%08X", $0)
                }.joined(separator: " "))
                let snapshot = machine.cpu.registerSnapshot
                print(snapshot.data.enumerated().map { String(format: "D%d=$%08X", $0.offset, $0.element) }.joined(separator: " "))
                print(snapshot.address.enumerated().map { String(format: "A%d=$%08X", $0.offset, $0.element) }.joined(separator: " "))
                print(String(format: "SR=$%04X", snapshot.status))
            }
            do {
                for _ in 0..<instructionLimit {
                    if machine.cpu.isStopped { break }
                    if recentPCs.count == 16 { recentPCs.removeFirst() }
                    recentPCs.append(machine.cpu.programCounter)
                    try machine.run(instructions: 1)
                }
                let outcome = machine.cpu.isStopped ? "CPU stopped (not proof of boot)" : "instruction limit reached (incomplete)"
                print(String(format: "Probe %@: %d instructions, PC=$%08X, stopped=%@",
                    outcome, machine.instructions, machine.cpu.programCounter, String(machine.cpu.isStopped)))
            } catch {
                print(String(format: "Probe halted after %d instructions at PC=$%08X: %@",
                    machine.instructions, machine.cpu.programCounter, String(describing: error)))
                printTrace()
                Foundation.exit(2)
            }
            printTrace()
            if !machine.cpu.isStopped { Foundation.exit(3) }
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        MainThreadWatch.shared.start()
        MacXTApp.main()
    }
}

struct MacXTApp: App {
    var body: some Scene {
        WindowGroup("MacXT") { EmulatorView() }
            .defaultSize(width: CGFloat(NeXTBus.videoWidth), height: CGFloat(NeXTBus.videoHeight))
            .windowToolbarStyle(.unifiedCompact(showsTitle: false))
            .commands { MenuCommands() }
    }
}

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
    /// Machine > Show Display: which of the machine's screens the window shows, when it
    /// has a NeXTdimension board and so two of them. Automatic follows the one that
    /// was drawn on last: the boot console on the MegaPixel Display, then the board's.
    enum Screen: String, CaseIterable, Identifiable {
        case automatic = "Automatic", main = "MegaPixel Display", dimension = "NeXTdimension"
        var id: String { rawValue }
    }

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
    // The watch of the picture (`watch`): the drawing steps counted at each of the last
    // seconds, what was last seen of the machine's pictures and of the frames, and when.
    private var watchTimer: Timer?
    private var watchdog = DisplayWatchdog()
    private var stagesBefore: [(time: Double, stages: DrawingStages)] = []
    private var watchedFrame = -1
    private var watchedFrameAt = 0.0
    private var watchedCommitted = 0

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
                         superCharger: superCharger == .normal ? nil : superCharger.rawValue)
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
    func name(of url: URL?) -> String? {
        url.map { $0.lastPathComponent + (FileManager.default.fileExists(atPath: $0.path) ? "" : " (missing)") }
    }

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

    func choose(_ title: String, in folder: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        // The panel shows its message above the files; its title it does not show.
        panel.message = title
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    @Published private(set) var creatingDiskImage = false

    func newBlankHardDisk() {
        let size = NSAlert()
        size.messageText = "New Blank Hard Disk Image"
        size.informativeText = "Size in MiB (16–2048). 1024 MiB is 1 GiB. The OPENSTEP installer must initialize the new disk."
        let field = NSTextField(string: "1024")
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        size.accessoryView = field
        size.addButton(withTitle: "Continue")
        size.addButton(withTitle: "Cancel")
        size.window.initialFirstResponder = field
        guard size.runModal() == .alertFirstButtonReturn else { return }
        guard let mebibytes = Int(field.stringValue), (16...2048).contains(mebibytes) else {
            NSAlert(error: DiskImageTools.ImageError.invalidSize).runModal()
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save a new hard disk image (existing files will not be replaced)"
        panel.nameFieldStringValue = "openstep-hd.img"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiskImageTools.createBlankHardDisk(at: url, mebibytes: mebibytes)
            let offer = NSAlert()
            offer.messageText = "Hard disk image created"
            offer.informativeText = "\(url.path)\n\nUse this disk for the next Start? The current machine and its disk will not be changed."
            offer.addButton(withTitle: "Use for Next Start")
            offer.addButton(withTitle: "Not Now")
            if offer.runModal() == .alertFirstButtonReturn { hardDiskURL = url }
        } catch { NSAlert(error: error).runModal() }
    }

    func createBootableOpenStepCD() {
        guard let source = choose("Choose the OPENSTEP 4.2 User CD image (original stays unchanged)", in: "Downloads") else { return }
        do { try DiskImageTools.validateOpenStepCD(at: source) }
        catch { NSAlert(error: error).runModal(); return }
        let panel = NSSavePanel()
        panel.title = "Save a bootable CD copy (existing files will not be replaced)"
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-m68k-boot.iso"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        creatingDiskImage = true
        Task {
            defer { creatingDiskImage = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DiskImageTools.createBootableOpenStepCopy(from: source, to: destination)
                }.value
                let offer = NSAlert()
                offer.messageText = "Bootable OPENSTEP CD copy created"
                offer.informativeText = "\(destination.path)\n\nThe original is unchanged. Insert this copy? This replaces the CD in the current machine, if it has a CD-ROM drive.\n\nWith a hard disk at SCSI ID 0 and a Turbo ROM, boot at NeXT> using:\nbsd(1,0,0)sdmach rootdev=sd1"
                offer.addButton(withTitle: "Insert Copy")
                offer.addButton(withTitle: "Not Now")
                if offer.runModal() == .alertFirstButtonReturn { insert(destination, in: .cdROM) }
            } catch { NSAlert(error: error).runModal() }
        }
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
            let media = try url.map { try Self.media(at: $0, for: drive, locked: locked) }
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

    /// Opens what `drive` is to hold and checks that the drive takes it.
    private static func media(at url: URL, for drive: NeXTMachine.Drive, locked: Bool = false) throws -> Media {
        let media = try Media(url: url, writable: drive == .floppy && !locked)
        switch drive {
        case .cdROM: _ = try SCSITarget(cdROMDrive: media)
        case .floppy:
            var floppy = Floppy()
            try floppy.insert(media)
        }
        return media
    }

    /// The floppy disk image with MacXT's applications for the guest (the WebBrowser for
    /// NeXTSTEP): in the application's resources, or for a build run from the source
    /// folder, in its Guest folder.
    static let toolsDisk: URL? = {
        if let url = Bundle.main.url(forResource: "MacXTTools", withExtension: "img") { return url }
        var folder = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = folder else { break }
            let url = current.appendingPathComponent("Guest/MacXTTools.img")
            if FileManager.default.fileExists(atPath: url.path) { return url }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }()

    /// Creates an empty floppy disk image of `bytes` at a place the user chooses and puts
    /// it in the drive. The guest has to initialize it.
    func insertBlankFloppy(bytes: Int) {
        let panel = NSSavePanel()
        panel.title = "Save the new floppy disk image"
        panel.nameFieldStringValue = "Floppy.img"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(count: bytes).write(to: url)
            insert(url, in: .floppy)
        } catch {
            mediaNotice = "Could not create \(url.lastPathComponent): \(error.localizedDescription)"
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
                targets[targets.count] = try SCSITarget(cdROMDrive: cdURL.map { try Self.media(at: $0, for: .cdROM) })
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
            if let floppyURL { try machine.insert(Self.media(at: floppyURL, for: .floppy, locked: floppyLocked), in: .floppy) }
            machine.bus.atcFrameCountsEnabled = atcSoundFix
            if networkOn {
                let network = UserNetwork()
                // The WebBrowser application in the machine connects to this.
                network.addService(port: WebBrowserProtocol.port) { WebBrowserService() }
                machine.bus.networkSpeed = networkSpeed
                let info = SystemInfoReport(machine: machine)
                network.addService(port: SystemInfoReport.port) { SystemInfoService(report: info) }
                network.addService(port: SystemInfoReport.clipboardPort) { SystemInfoClipboardService(report: info) }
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

    /// Called once a second by a timer of its own, whether or not anything is drawn: the
    /// status line and the toolbar's notices come from `refresh`, which the drawing calls,
    /// and say nothing once it stops. What it finds goes to the log file whether or not
    /// Log Status is on: frames Metal lost or refused, and a picture of the machine that
    /// waits to be shown while no frame is presented (`DisplayWatchdog`), with the drawing
    /// steps counted now and some seconds before and, if the window is in sight, a sample
    /// of what every thread does.
    private func watch() {
        guard let renderer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let stages = renderer.stages
        if let last = stagesBefore.last?.stages {
            if stages.givenUp != last.givenUp {
                record("Display: \(stages.givenUp) frame(s) not reported finished within a second; drawing goes on without them")
            }
            if stages.errors != last.errors {
                record("Display: Metal reported \(stages.errors) frame(s) finished with an error, the last: \(stages.lastError ?? "none")")
            }
        }
        stagesBefore.append((now, stages))
        if stagesBefore.count > Int(DisplayWatchdog.patience) + 1 { stagesBefore.removeFirst() }
        guard let emulator else { return }
        let snapshot = emulator.latest()
        if snapshot.frame != watchedFrame {
            watchedFrame = snapshot.frame
            watchedFrameAt = now
        }
        // Behind: there is a picture to show and no frame went out in the last second.
        let behind = (snapshot.frame != shownFrame || renderer.hasUnshownPicture) && stages.committed == watchedCommitted
        watchedCommitted = stages.committed
        let (inSight, viewState) = viewState()
        switch watchdog.check(behind: behind, inSight: inSight, now: now) {
        case .recovered(let after):
            record(String(format: "Display: pictures are shown again, %.0f s after the first one was not", after))
        case let event?:
            let frozen = event == .frozen
            var lines = [frozen
                ? "Display: THE PICTURE STANDS STILL. The machine has a picture that no frame has shown for \(Int(DisplayWatchdog.patience)) s, with the window in sight."
                : "Display: no frame shown for \(Int(DisplayWatchdog.patience)) s while the window is out of sight or its display asleep; the machine has a picture waiting."]
            if let first = stagesBefore.first {
                lines.append(String(format: "  %.0f s before: %@", now - first.time, first.stages.description))
            }
            lines.append("  now: \(stages.description)")
            lines.append("  view: \(viewState)")
            lines.append(String(format: "  machine: %@, picture %d published %.0f s ago, picture %d handed to the display%@",
                                snapshot.failure.map { "halted (\($0))" } ?? (running ? "running" : "paused"),
                                snapshot.frame, now - watchedFrameAt, shownFrame,
                                renderer.hasUnshownPicture ? " and not shown" : ""))
            if frozen { lines.append("  sample: \(DiagnosticLog.shared.sample())") }
            record(lines.joined(separator: "\n"))
        case nil:
            break
        }
    }

    /// Whether the window can be seen, and what there is to say of the view for a report.
    private func viewState() -> (inSight: Bool, text: String) {
        guard let view else { return (false, "none") }
        guard let window = view.window else { return (false, "in no window, paused \(view.isPaused)") }
        let display = (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let asleep = display.map { CGDisplayIsAsleep($0) != 0 }
        let occluded = !window.occlusionState.contains(.visible)
        let text = "paused \(view.isPaused), window visible \(window.isVisible), occluded \(occluded), miniaturized \(window.isMiniaturized)"
            + ", display \(window.screen?.localizedName ?? "none")\(display.map { " (\($0))" } ?? "")"
            + ", display asleep \(asleep.map(String.init) ?? "unknown")"
            + ", drawable \(Int(view.drawableSize.width)) x \(Int(view.drawableSize.height))"
        return (window.isVisible && !occluded && !window.isMiniaturized && asleep == false, text)
    }

    private func report(_ line: String) {
        status = line
        if logsStatus { record(line) }
    }

    private func record(_ line: String) { DiagnosticLog.shared.write(line) }
}

/// The Machine and Debug menus of the window in front, and its sizes in the Window menu.
struct MenuCommands: Commands {
    @FocusedObject private var session: EmulatorSession?

    var body: some Commands {
        CommandMenu("Machine") {
            if let session {
                MachineItems(session: session)
                Divider()
            }
            Toggle("Real Speed", isOn: Binding(get: { session?.limitsSpeed ?? false },
                                               set: { session?.limitsSpeed = $0 }))
                .disabled(session == nil)
            Menu("Super Charger") {
                Text("Applies on Next Start (Not Reset)")
                Picker("Speed", selection: Binding(get: { session?.superCharger ?? .normal }, set: { session?.superCharger = $0 })) {
                    ForEach(MachineSpeed.allCases, id: \.self) { speed in
                        Text(speed == .normal ? "Off" : "\(speed.rawValue)×").tag(speed)
                    }
                }
                .pickerStyle(.inline)
            }
            .disabled(session == nil)
            // A size the machine chosen cannot have is off: another than NeXT's needs a 68040.
            Menu("Screen Size") {
                ForEach(ScreenSize.all, id: \.self) { size in
                    Toggle(size.name, isOn: Binding(get: { session?.screenSizeAtStart == size },
                                                    set: { _ in session?.screenSizeChoice = size }))
                        .disabled(!(session?.takes(size) ?? false))
                }
            }
            .disabled(session == nil)
            Picker("Show Display", selection: Binding(get: { session?.screen ?? .automatic },
                                                      set: { session?.screen = $0 })) {
                ForEach(EmulatorSession.Screen.allCases) { screen in Text(screen.rawValue).tag(screen) }
            }
            .disabled(session?.dimensionURL == nil)
            Toggle("CD-ROM Drive", isOn: Binding(get: { session?.cdDrive ?? true }, set: { session?.cdDrive = $0 }))
                .disabled(session == nil)
            Toggle("Network", isOn: Binding(get: { session?.networkOn ?? true }, set: { session?.networkOn = $0 }))
                .disabled(session == nil)
            Picker("Network Speed", selection: Binding(get: { session?.networkSpeed ?? 10 }, set: { session?.networkSpeed = $0 })) {
                ForEach(Ethernet.speeds, id: \.self) { speed in
                    Text(speed < 1000 ? "\(speed) Mb" : speed == 1000 ? "1 Gb" : "2.5 Gb").tag(speed)
                }
            }
            .disabled(session == nil || !(session?.networkOn ?? true))
            Toggle("Sound", isOn: Binding(get: { session?.soundOn ?? true }, set: { session?.soundOn = $0 }))
                .disabled(session == nil)
            Toggle("ATC Sound Fix", isOn: Binding(get: { session?.atcSoundFix ?? true }, set: { session?.atcSoundFix = $0 }))
                .disabled(session == nil)
        }
        CommandMenu("Disk") {
            if let session {
                Button("New Blank Hard Disk Image…") { session.newBlankHardDisk() }
                Button(session.creatingDiskImage ? "Creating Bootable CD Copy…" : "Create Bootable OPENSTEP CD Copy…") {
                    session.createBootableOpenStepCD()
                }.disabled(session.creatingDiskImage)
                Divider()
                DriveItems(session: session, drive: .cdROM)
                Divider()
                DriveItems(session: session, drive: .floppy)
            }
        }
        CommandMenu("Debug") {
            Toggle("Log Status", isOn: Binding(get: { session?.logsStatus ?? false },
                                               set: { session?.logsStatus = $0 }))
                .disabled(session == nil)
        }
        // 100% is one point of the Mac's display for each guest pixel: a 1920 by 1080
        // picture for a 1920 by 1080 guest screen. A size the display has no room for is off.
        CommandGroup(after: .windowSize) {
            ForEach(ScreenSize.windowScales, id: \.self) { percent in
                Toggle("\(percent)% Size", isOn: Binding(get: { session?.windowScale == percent },
                                                         set: { _ in session?.setWindowScale(percent) }))
                    .disabled(!(session?.windowFits(percent) ?? false))
            }
        }
    }
}

/// What can be done with one of the removable drives: the items of the Disk menu and of
/// the drive's menu in the toolbar.
struct DriveItems: View {
    @ObservedObject var session: EmulatorSession
    let drive: NeXTMachine.Drive

    var body: some View {
        switch drive {
        case .cdROM:
            Button("Insert CD-ROM Image…") {
                if let url = session.choose("Choose a CD-ROM image, such as an .iso file (read only)", in: "Downloads") {
                    session.insert(url, in: .cdROM)
                }
            }
            // A disc in one of the Mac's own drives, read through its device.
            let discs = session.hostDiscs
            Menu("Use CD-ROM Drive") {
                ForEach(discs) { disc in
                    Toggle(disc.name, isOn: Binding(get: { session.cdURL == disc.url },
                                                   set: { selected in
                        if selected { session.insert(disc.url, in: .cdROM) }
                    }))
                }
                if discs.isEmpty { Text("No Disc in a Drive of This Mac") }
            }
            Button("Eject CD-ROM") { session.insert(nil, in: .cdROM) }.disabled(session.cdURL == nil)
        case .floppy:
            // The guest writes to the image, unless it is put in write-protected.
            Button("Insert Floppy Disk Image…") { choose(locked: false) }
            Button("Insert Floppy Disk Image Write-Protected…") { choose(locked: true) }
            Menu("New Blank Floppy Disk") {
                Button("720 KB…") { session.insertBlankFloppy(bytes: Floppy.sizes[0]) }
                Button("1.44 MB…") { session.insertBlankFloppy(bytes: Floppy.sizes[1]) }
                Button("2.88 MB…") { session.insertBlankFloppy(bytes: Floppy.sizes[2]) }
            }
            // Write-protected: it is the application's own copy.
            Button("Insert MacXT Tools Disk") {
                if let url = EmulatorSession.toolsDisk { session.insert(url, in: .floppy, locked: true) }
            }.disabled(EmulatorSession.toolsDisk == nil)
            Button("Eject Floppy Disk") { session.insert(nil, in: .floppy) }.disabled(session.floppyURL == nil)
        }
    }

    private func choose(locked: Bool) {
        let title = "Choose a floppy disk image of 720 KB, 1.44 MB or 2.88 MB" + (locked ? " (read only)" : " (it will be written to)")
        if let url = session.choose(title, in: "Downloads") { session.insert(url, in: .floppy, locked: locked) }
    }
}

/// A notice of the toolbar for what takes a while: one, two and three dots follow it in
/// turn, half a second each.
private struct WaitingNotice: View {
    let text: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let dots = Int(context.date.timeIntervalSinceReferenceDate * 2) % 3 + 1
            // The dots that are not shown keep their room, so the words do not move.
            Text("\(text)\(String(repeating: ".", count: dots))\(Text(String(repeating: ".", count: 3 - dots)).foregroundStyle(.clear))")
                .font(.callout).lineLimit(1)
        }
    }
}

struct EmulatorView: View {
    @StateObject private var session = EmulatorSession(store: MachineStore.standard)

    var body: some View {
        Group {
            // The window keeps the guest screen's shape (`GuestView`), so the picture fills it.
            if session.renderer != nil {
                MetalScreen(session: session)
            } else {
                ContentUnavailableView("Metal unavailable", systemImage: "display.trianglebadge.exclamationmark")
            }
        }
        .frame(minWidth: 560, minHeight: 416)
        .toolbar {
            ToolbarItemGroup {
                Group {
                    // The machine: a ready-made one or a saved one, with its ROM (`MachineItems`).
                    Menu(session.machineName) {
                        MachineItems(session: session)
                    }.help("The machine that Start builds: a ready-made one, or one you saved with its disks")
                    Button(session.name(of: session.hardDiskURL) ?? "Hard Disk…") {
                        if let url = session.choose("Choose a hard disk image (it will be written to)", in: "Documents") { session.hardDiskURL = url }
                    }
                    Menu(session.cdName ?? "CD-ROM…") {
                        DriveItems(session: session, drive: .cdROM)
                    }.help("CD-ROM drive: an image file or a disc in one of this Mac's drives")
                    Menu(session.name(of: session.floppyURL) ?? "Floppy…") {
                        DriveItems(session: session, drive: .floppy)
                    }.help("Floppy disk drive: an image file of 720 KB, 1.44 MB or 2.88 MB")
                    // A machine whose ROM was never chosen asks for it here.
                    Button("Start") {
                        session.askForROMs()
                        session.start()
                    }
                    Button(session.running ? "Pause" : "Resume") { session.togglePause() }.disabled(!session.hasMachine)
                    Button("Reset") { session.reset() }.disabled(!session.hasMachine)
                }
                .controlSize(.small)
            }
            if session.notice != nil || session.mouseCaptured {
                ToolbarItem { Spacer() }
            }
            if let notice = session.notice {
                ToolbarItem {
                    if notice == EmulatorSession.shutdownNotice {
                        WaitingNotice(text: notice)
                    } else {
                        Text(notice).font(.callout).lineLimit(1).help(notice)
                    }
                }
            }
            if session.mouseCaptured {
                ToolbarItem {
                    Text("(esc)ape key exits mouse").font(.callout).lineLimit(1)
                }
            }
        }
        .focusedSceneObject(session)
        .sheet(isPresented: $session.managingMachines) { MachineList(session: session) }
        .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
    }
}

