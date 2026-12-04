import AppKit
import MetalKit
import SwiftUI

@main
@MainActor
struct MacXTEntry {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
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
            let model = args.firstIndex(of: "--cpu").flatMap { index in
                args.indices.contains(index + 1) ? CPUModel(rawValue: args[index + 1]) : nil
            } ?? .m68040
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
                    target = try SCSITarget(url: URL(fileURLWithPath: args[index + 1]), medium: medium)
                } catch {
                    print("SCSI image load failed: \(error)")
                    Foundation.exit(1)
                }
                print("Read-only SCSI ID 0: \(medium == .disk ? "disk" : "CD-ROM"), \(target!.blockCount) blocks of \(target!.blockSize) bytes")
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
/// device) on the command line choose the files and start at once;
/// `--color` makes the machine a NeXTstation Color and `--turbo` a turbo board (NeXTcube
/// Turbo, or with `--color` NeXTstation Turbo Color), which needs a turbo ROM.
/// `--screen 1920x1080` gives a turbo machine that screen (Machine > 1920 × 1080 Screen).
/// `--dimension PATH` installs a NeXTdimension board with that EEPROM image in a NeXTcube.
@MainActor
final class EmulatorSession: ObservableObject {
    /// Which of the machine's screens the window shows. Automatic follows the one that
    /// was drawn on last: the boot console on the MegaPixel Display, then the board's.
    enum Screen: String, CaseIterable, Identifiable {
        case automatic = "Automatic", main = "MegaPixel Display", dimension = "NeXTdimension"
        var id: String { rawValue }
    }

    @Published var model: CPUModel = .m68040
    @Published var machine: MachineType = .cube
    @Published var running = false
    @Published var limitsSpeed = false { didSet { emulator?.limitsSpeed = limitsSpeed } }
    /// Machine > 1920 × 1080 Screen: the next machine started has a screen of that size
    /// instead of 1120 by 832, if it is a turbo machine (`ScreenSize`).
    @Published var wideScreen = false
    @Published var romURL: URL?
    @Published var hardDiskURL: URL?
    /// The disc in the CD-ROM drive: an image file, or the device of a disc in one of the
    /// host's drives. Change it with `insert(_:in:)`.
    @Published private(set) var cdURL: URL?
    /// Machine > Sound. Off, the guest still plays its sounds but none is heard.
    @Published var soundOn = true { didSet { emulator?.sound.isMuted = !soundOn } }
    /// The EEPROM image of a NeXTdimension board; with it the board is in slot 2.
    @Published var dimensionURL: URL?
    @Published var screen: Screen = .automatic
    /// Debug > Log Status. While on, the status line (state, instruction count and program
    /// counter, once a second while it changes) and the start and failure messages go to
    /// ~/Library/Logs/MacXT/MacXT-<process ID>.log, beginning with the latest one.
    @Published var logsStatus = false { didSet { if logsStatus && !oldValue { record(status) } } }
    /// Shown at the right end of the toolbar while the machine is not running: "Safe to quit
    /// MacXT" once the guest has powered itself down, otherwise what halted it or kept it
    /// from starting.
    @Published private(set) var notice: String?
    /// True once a machine was started: Pause and Reset have one to act on.
    @Published private(set) var hasMachine = false
    private static let poweredDown = String(describing: RTCSerial.Unsupported.powerDown)
    let renderer: MetalDisplay?
    private var emulator: Emulator?
    private var player: SoundPlayer?
    private var seenEjections: [NeXTMachine.Drive: Int] = [:]
    private var mediaNotice: String?
    private var shownFrame = -1
    private var shownDimension = false
    private var color = false
    private var turbo = false
    private var screenSize = ScreenSize.standard
    private weak var view: GuestView?
    private var status = "Choose a NeXT ROM (Rev 3.x for the Turbo machines) and disk images, then Start."
    private var reportedAt = 0.0
    private var log: FileHandle?
    private let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init() {
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw DisplayError.resource("Metal device") }
            renderer = try MetalDisplay(device: device)
        } catch {
            renderer = nil
            status = "Metal initialization failed: \(error)"
        }
        renderer?.onRefresh = { [weak self] in self?.refresh() }
        let arguments = CommandLine.arguments
        func path(after flag: String) -> URL? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return URL(fileURLWithPath: arguments[index + 1])
        }
        romURL = path(after: "--rom")
        hardDiskURL = path(after: "--hd")
        cdURL = path(after: "--cd")
        soundOn = !arguments.contains("--no-sound")
        dimensionURL = path(after: "--dimension")
        machine = MachineType(color: arguments.contains("--color"), turbo: arguments.contains("--turbo"))
        if let index = arguments.firstIndex(of: "--screen"), arguments.indices.contains(index + 1) {
            wideScreen = arguments[index + 1] == "1920x1080"
        }
        watchHostDiscs()
        if romURL != nil { start() }
    }

    func attach(_ view: GuestView) {
        view.onInput = { [weak self] input in self?.emulator?.send(input) }
        // Told while the window is laid out, so the menu hears of it afterwards.
        view.onScaleChange = { [weak self] scale in
            DispatchQueue.main.async { if self?.windowScale != scale { self?.windowScale = scale } }
        }
        view.screen = screenSize
        self.view = view
    }

    /// The picture's size in percent of the guest screen, while it is one of those in
    /// the Window menu (`ScreenSize.windowScales`).
    @Published private(set) var windowScale: Int?
    func setWindowScale(_ percent: Int) { view?.setScale(percent) }
    func windowFits(_ percent: Int) -> Bool { view?.fits(percent) ?? false }

    func choose(_ title: String, in folder: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The medium in one of the removable drives.
    func url(in drive: NeXTMachine.Drive) -> URL? {
        switch drive {
        case .cdROM: cdURL
        }
    }

    /// Puts the image or device at `url` in `drive`, or with nil ejects what is there. A
    /// running machine sees the change at once; otherwise it is what the next one starts with.
    func insert(_ url: URL?, in drive: NeXTMachine.Drive) {
        do {
            let media = try url.map { try Self.media(at: $0, for: drive) }
            switch drive {
            case .cdROM: cdURL = url
            }
            emulator?.insert(media, in: drive)
            mediaNotice = nil
        } catch {
            mediaNotice = "Could not insert \(url?.lastPathComponent ?? ""): \(error)"
        }
        if emulator == nil || mediaNotice != nil { notice = mediaNotice }
    }

    /// Opens what `drive` is to hold and checks that the drive takes it.
    private static func media(at url: URL, for drive: NeXTMachine.Drive) throws -> Media {
        let media = try Media(url: url)
        switch drive {
        case .cdROM: _ = try SCSITarget(cdROMDrive: media)
        }
        return media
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
        guard let romURL else { return }
        emulator?.stop()
        emulator = nil
        player?.stop()
        player = nil
        running = false
        hasMachine = false
        notice = nil
        mediaNotice = nil
        do {
            var targets: [Int: SCSITarget] = [:]
            if let hardDiskURL { targets[0] = try SCSITarget(writableDisk: hardDiskURL) }
            targets[targets.count] = try SCSITarget(cdROMDrive: cdURL.map { try Self.media(at: $0, for: .cdROM) })
            // The clock chip starts at the host's time; see `SCSITarget.clockTime`.
            let now = Int(Date().timeIntervalSince1970)
            for id in targets.keys { targets[id]?.clockTime = now }
            let machine = try NeXTMachine(rom: Data(contentsOf: romURL), model: model, machine: self.machine,
                                          screen: wideScreen && self.machine.isTurbo ? .hd : .standard,
                                          scsiTargets: targets,
                                          dimensionROM: dimensionURL.map { try Data(contentsOf: $0) })
            color = machine.bus.color
            turbo = machine.bus.turbo
            screenSize = machine.bus.screen
            view?.screen = screenSize
            shownFrame = -1
            let emulator = Emulator(machine: machine)
            emulator.limitsSpeed = limitsSpeed
            emulator.sound.isMuted = !soundOn
            emulator.start()
            self.emulator = emulator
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
                renderer?.upload(DimensionBoard.rgba(vram: vram, enabled: snapshot.dimensionEnabled))
            } else {
                renderer?.upload(NeXTBus.rgba(video: snapshot.video, color: color, turbo: turbo, screen: screenSize),
                                 screen: screenSize)
            }
        }
        player?.service()
        // A medium the guest ejected is no longer in its drive.
        for (drive, count) in snapshot.ejections where count != seenEjections[drive, default: 0] {
            seenEjections[drive] = count
            switch drive {
            case .cdROM: cdURL = nil
            }
        }
        let stopped = snapshot.failure.map { $0 == Self.poweredDown ? "Safe to quit MacXT" : "Halted: \($0)" } ?? mediaNotice
        if stopped != notice { notice = stopped }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - reportedAt >= 1 else { return }
        reportedAt = now
        let state = snapshot.failure.map { "Halted: \($0)" } ?? (running ? "Running" : "Paused")
        let next = String(format: "%@ | %d million instructions | PC $%08X", state,
                          snapshot.instructions / 1_000_000, snapshot.programCounter)
        if next != status { report(next) }
    }

    private func report(_ line: String) {
        status = line
        if logsStatus { record(line) }
    }

    private func record(_ line: String) {
        if log == nil {
            let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Logs/MacXT", isDirectory: true)
            let url = directory.appendingPathComponent("MacXT-\(ProcessInfo.processInfo.processIdentifier).log")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            log = try? FileHandle(forWritingTo: url)
        }
        try? log?.write(contentsOf: Data("\(stamp.string(from: Date()))  \(line)\n".utf8))
    }
}

/// The Machine and Debug menus of the window in front, and its sizes in the Window menu.
struct MenuCommands: Commands {
    @FocusedObject private var session: EmulatorSession?

    var body: some Commands {
        CommandMenu("Machine") {
            Toggle("Real Speed", isOn: Binding(get: { session?.limitsSpeed ?? false },
                                               set: { session?.limitsSpeed = $0 }))
                .disabled(session == nil)
            Toggle("1920 × 1080 Screen", isOn: Binding(get: { session?.wideScreen ?? false },
                                                       set: { session?.wideScreen = $0 }))
                .disabled(session == nil)
            Picker("Screen", selection: Binding(get: { session?.screen ?? .automatic },
                                                set: { session?.screen = $0 })) {
                ForEach(EmulatorSession.Screen.allCases) { screen in Text(screen.rawValue).tag(screen) }
            }
            .disabled(session?.dimensionURL == nil)
            Toggle("Sound", isOn: Binding(get: { session?.soundOn ?? true }, set: { session?.soundOn = $0 }))
                .disabled(session == nil)
        }
        CommandMenu("Disk") {
            if let session { DriveItems(session: session, drive: .cdROM) }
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
                    Button(disc.name) { session.insert(disc.url, in: .cdROM) }
                }
                if discs.isEmpty { Text("No Disc in a Drive of This Mac") }
            }
            Button("Eject CD-ROM") { session.insert(nil, in: .cdROM) }.disabled(session.cdURL == nil)
        }
    }
}

struct EmulatorView: View {
    @StateObject private var session = EmulatorSession()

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
                    // A picker in a toolbar shows only its arrows; a menu shows the choice.
                    Menu(session.model.rawValue) {
                        Picker("CPU", selection: $session.model) {
                            ForEach(CPUModel.allCases) { model in Text(model.rawValue).tag(model) }
                        }.pickerStyle(.inline).labelsHidden()
                    }.help("CPU")
                    Menu(session.machine.rawValue) {
                        Picker("Machine", selection: $session.machine) {
                            ForEach(MachineType.allCases) { machine in Text(machine.rawValue).tag(machine) }
                        }.pickerStyle(.inline).labelsHidden()
                    }.help("Machine")
                    Button(session.romURL?.lastPathComponent ?? "ROM…") {
                        if let url = session.choose("Choose a 64 or 128 KiB NeXT ROM (Rev 3.x for the Turbo machines)", in: "Downloads") { session.romURL = url }
                    }
                    Button(session.hardDiskURL?.lastPathComponent ?? "Hard Disk…") {
                        if let url = session.choose("Choose a hard disk image (it will be written to)", in: "Documents") { session.hardDiskURL = url }
                    }
                    Menu(session.cdURL?.lastPathComponent ?? "CD-ROM…") {
                        DriveItems(session: session, drive: .cdROM)
                    }.help("CD-ROM drive: an image file or a disc in one of this Mac's drives")
                    Menu(session.dimensionURL == nil ? "NeXTdimension…" : "NeXTdimension") {
                        Button("Choose EEPROM Image…") {
                            if let url = session.choose("Choose the NeXTdimension board's 128 KiB EEPROM image", in: "Downloads") { session.dimensionURL = url }
                        }
                        Button("Remove Board") { session.dimensionURL = nil }.disabled(session.dimensionURL == nil)
                    }.help("NeXTdimension board in a NeXTcube: 32-bit color on its own screen (Machine > Screen)")
                    Button("Start") { session.start() }.disabled(session.romURL == nil)
                    Button(session.running ? "Pause" : "Resume") { session.togglePause() }.disabled(!session.hasMachine)
                    Button("Reset") { session.reset() }.disabled(!session.hasMachine)
                }
                .controlSize(.small)
            }
            if let notice = session.notice {
                ToolbarItem { Spacer() }
                ToolbarItem {
                    Text(notice).font(.callout).lineLimit(1).help(notice)
                }
            }
        }
        .focusedSceneObject(session)
        .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
    }
}

