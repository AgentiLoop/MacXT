// MacXT's entry point, scene, menus and window, written from CLEANROOM_SPEC.md (8.1–8.3):
// the command line (--cpu, --web-host, --windowless, the windowless --probe-rom), then the SwiftUI app
// with its Machine, Disk, Debug and Window menus and the toolbar over the guest's screen.

import AppKit
import GuestBrowserHost
import GuestScreen
import i860Xp
import Intel82077
import MacXTMachine
import MB8795Ethernet
import LANBridge
import MetalKit
import StartupDisk
import NeXTdimension
import PostScriptPrinting
import SharedFolder
import SCSITargetKit
import SwiftUI

// MARK: - Command line

/// The words the program was started with.
private struct Words {
    let all: [String]

    func has(_ flag: String) -> Bool { all.contains(flag) }

    /// The word after `flag`, if both are there.
    func word(after flag: String) -> String? {
        guard let at = all.firstIndex(of: flag) else { return nil }
        return follower(of: at)
    }

    private func follower(of index: Int) -> String? {
        all.indices.contains(index + 1) ? all[index + 1] : nil
    }

    /// MacXT builds 68040 and 68060 machines: any `--cpu` must name one of them.
    var asksForAnotherCPU: Bool {
        all.indices.contains { all[$0] == "--cpu" && CPUModel(rawValue: follower(of: $0) ?? "") == nil }
    }
}

/// `--probe-rom`: runs a ROM with no window, one instruction at a time, and reports where
/// it got to. A probe that ends at its limit proves nothing about booting.
private struct Probe {
    /// A command line the probe cannot follow, or a file it cannot use.
    struct Refusal: Error {
        let words: String
    }

    /// The addresses of the last instructions attempted, oldest first.
    struct Trail {
        static let length = 16
        private(set) var addresses: [UInt32] = []

        mutating func note(_ address: UInt32) {
            if addresses.count == Self.length { addresses.removeFirst() }
            addresses.append(address)
        }
    }

    static let limits = 1...100_000_000
    static let usualLimit = 100_000

    /// The one read-only SCSI target a probe may be given, by the flag that names its image.
    enum Drive: String, CaseIterable {
        case disk = "--scsi-disk"
        case cdROM = "--scsi-cdrom"

        var flag: String { rawValue }

        var medium: SCSITarget.Medium {
            switch self {
            case .disk: .disk
            case .cdROM: .cdROM
            }
        }

        var name: String {
            switch self {
            case .disk: "disk"
            case .cdROM: "CD-ROM"
            }
        }
    }

    let limit: Int
    let machine: NeXTMachine

    init(rom path: String, words: Words) throws {
        if words.has("--probe-limit") {
            guard let count = words.word(after: "--probe-limit").flatMap({ Int($0) }), Self.limits ~= count else {
                throw Refusal(words: "--probe-limit must be an integer from \(Self.limits.lowerBound) through \(Self.limits.upperBound)")
            }
            limit = count
        } else {
            limit = Self.usualLimit
        }
        let board = MachineType(color: words.has("--color"), turbo: words.has("--turbo"))

        let asked = Drive.allCases.filter { words.has($0.flag) }
        guard asked.count < 2 else {
            throw Refusal(words: "Specify only one of --scsi-disk or --scsi-cdrom (one target at ID 0)")
        }
        var targets: [Int: SCSITarget] = [:]
        if let drive = asked.first {
            guard let image = words.word(after: drive.flag), !image.hasPrefix("--") else {
                throw Refusal(words: "\(drive.flag) requires an image path")
            }
            do {
                let target = try SCSITarget(url: URL(fileURLWithPath: image), medium: drive.medium)
                print("Read-only SCSI ID 0: \(drive.name), \(target.blockCount) blocks of \(target.blockSize) bytes")
                targets[0] = target
            } catch {
                throw Refusal(words: "SCSI image load failed: \(error)")
            }
        }
        do {
            let rom = try Data(contentsOf: URL(fileURLWithPath: path))
            machine = try NeXTMachine(rom: rom, model: .m68040, machine: board, scsiTargets: targets)
        } catch {
            throw Refusal(words: "ROM load failed: \(error)")
        }
    }

    /// Runs the probe, prints its findings and answers the process's exit status.
    func run() -> Int32 {
        print(String(format: "ROM loaded, CPU 68040, reset PC=$%08X", machine.programCounter))
        var trail = Trail()
        var done = 0
        do {
            while done < limit, !machine.isStopped {
                trail.note(machine.programCounter)
                try machine.run(instructions: 1)
                done += 1
            }
        } catch {
            print(String(format: "Probe halted after %d instructions at PC=$%08X: ", done, machine.programCounter) + "\(error)")
            describe(trail)
            return 2
        }
        let stopped = machine.isStopped
        let ending = stopped ? "CPU stopped (not proof of boot)" : "instruction limit reached (incomplete)"
        print("Probe \(ending): " + String(format: "%d instructions, PC=$%08X", done, machine.programCounter)
              + ", stopped=\(stopped)")
        describe(trail)
        return stopped ? 0 : 3
    }

    private func describe(_ trail: Trail) {
        let hex = { (value: UInt32) in String(format: "$%08X", value) }
        let registers = machine.registerSnapshot
        let row = { (letter: String, values: [UInt32]) in
            values.enumerated().map { "\(letter)\($0.offset)=" + hex($0.element) }.joined(separator: " ")
        }
        print("Last attempted instruction PCs: " + trail.addresses.map(hex).joined(separator: " "))
        print(row("D", registers.data))
        print(row("A", registers.address))
        print(String(format: "SR=$%04X", registers.status))
    }
}

@MainActor
public enum MacXTEntry {
    public static func main() {
        let words = Words(all: CommandLine.arguments)
        if words.asksForAnotherCPU {
            print("MacXT supports 68040 and 68060 machines; --cpu requires 68040 or 68060.")
            exit(1)
        }
        if words.has("--web-host") { WebHostServer.run() }
        if words.has("--windowless") {
            do {
                exit(try Windowless(arguments: words.all).run().status)
            } catch let refusal as Windowless.Refusal {
                print(refusal.words)
            } catch {
                print("\(error)")
            }
            exit(1)
        }
        if let rom = words.word(after: "--probe-rom") {
            do {
                exit(try Probe(rom: rom, words: words).run())
            } catch let refusal as Probe.Refusal {
                print(refusal.words)
            } catch {
                print("\(error)")
            }
            exit(1)
        }
        NSApplication.shared.setActivationPolicy(.regular)
        GuestView.ownsHostCursor = true
        MainThreadWatch.shared.start()
        MacXTApp.main()
    }
}

// MARK: - Scene

struct MacXTApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup("MacXT") {
            EmulatorView()
        }
        .defaultSize(width: CGFloat(ScreenSize.standard.width), height: CGFloat(ScreenSize.standard.height))
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { MenuCommands() }
    }
}

// MARK: - Menus

struct MenuCommands: Commands {
    /// The session of the window that has the focus, if any has.
    @FocusedObject private var session: EmulatorSession?

    private static let nextStart = "Applies on Next Start (Not Reset)"

    /// A setting of the focused window's session; `idle` stands in while there is none.
    private func setting<Value>(_ path: ReferenceWritableKeyPath<EmulatorSession, Value>, idle: Value) -> Binding<Value> {
        Binding(get: { session?[keyPath: path] ?? idle }, set: { session?[keyPath: path] = $0 })
    }

    private func switchItem(_ title: String, _ path: ReferenceWritableKeyPath<EmulatorSession, Bool>) -> some View {
        Toggle(title, isOn: setting(path, idle: false)).disabled(session == nil)
    }

    private static func speedLabel(megabits: Int) -> String {
        switch megabits {
        case 1000: "1 Gb"
        case 2500: "2.5 Gb"
        default: "\(megabits) Mb"
        }
    }

    var body: some Commands {
        CommandMenu("Machine") {
            if let session { MachineItems(session: session) }
            Divider()
            Button("Press Power Key") { session?.pressPowerKey() }
                .disabled(session?.romURL == nil)
            Divider()

            Menu("Screen Size") {
                ForEach(ScreenSize.all, id: \.self) { size in
                    Toggle(size.name, isOn: Binding(get: { session?.screenSizeAtStart == size },
                                                    set: { _ in session?.screenSizeChoice = size }))
                        .disabled(!(session?.takes(size) ?? false))
                }
            }
            .disabled(session == nil)
            Picker("Show Display", selection: setting(\.screen, idle: .automatic)) {
                ForEach(EmulatorSession.Screen.allCases) { screen in
                    Text(screen.rawValue).tag(screen)
                }
            }
            .disabled(session?.dimensionURL == nil)
            switchItem("CD-ROM Drive", \.cdDrive)
            switchItem("Optical Disk Drive", \.opticalDrive)
            switchItem("Network", \.networkOn)
            Picker("Network Speed", selection: setting(\.networkSpeed, idle: 10)) {
                ForEach(Ethernet.speeds, id: \.self) { speed in
                    Text(Self.speedLabel(megabits: speed)).tag(speed)
                }
            }
            .disabled(session == nil || !(session?.networkOn ?? true))
            Picker("Network Connection", selection: setting(\.bridgeInterface, idle: nil)) {
                Text("Private Network (NAT)").tag(String?.none)
                ForEach(BPFLink.interfaces(), id: \.self) { name in
                    Text("Bridged to " + name).tag(String?.some(name))
                }
            }
            .disabled(session == nil || !(session?.networkOn ?? true))
            Button("Forwarded Ports…") { session?.chooseForwardedPorts() }
                .disabled(session == nil || !(session?.networkOn ?? true) || session?.bridgeInterface != nil)
            Menu("Print To") { PrintItems(session: session) }
                .disabled(session == nil || !(session?.networkOn ?? true) || session?.bridgeInterface != nil)
            Toggle("Shared Clipboard", isOn: setting(\.clipboardOn, idle: true))
                .disabled(session == nil || !(session?.networkOn ?? true) || session?.bridgeInterface != nil)
            Menu("Shared Folder") { SharedFolderItems(session: session) }
                .disabled(session == nil || !(session?.networkOn ?? true) || session?.bridgeInterface != nil)
            Menu("NVRAM File") {
                Text(session?.nvramURL.map { "Kept in " + $0.lastPathComponent } ?? "Not kept: defaults at every Start")
                Button("Keep NVRAM in File…") { session?.chooseNVRAMFile() }
                Button("Don't Keep NVRAM") { session?.nvramURL = nil }
                    .disabled(session?.nvramURL == nil)
            }
            .disabled(session == nil)
            switchItem("Sound", \.soundOn)
            switchItem("Microphone", \.microphoneOn)
            switchItem("ATC Sound Fix", \.atcSoundFix)
        }
        CommandMenu("CPU") {
            Text(Self.nextStart)
            Picker("Processor", selection: setting(\.model, idle: .m68040)) {
                ForEach(CPUModel.allCases) { Text(CPUMenu.title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .disabled(session == nil)
        }
        CommandMenu("Boot") {
            Text(Self.nextStart)
            Picker("Boot Mode", selection: setting(\.verboseBoot, idle: true)) {
                Text("Verbose").tag(true)
                Text("Graphical").tag(false)
            }
            .pickerStyle(.inline)
            .disabled(session == nil)
            Divider()
            Toggle("Compiled Code (JIT)", isOn: setting(\.compiledCode, idle: false))
                .disabled(session == nil || !EmulatorSession.compiledCodeAvailable)
            Picker("Efficiency", selection: setting(\.efficiency, idle: .mc68060)) {
                Text("Off").tag(EfficiencyMode.off)
                Text("68060 Only").tag(EfficiencyMode.mc68060)
                Text("68040 and 68060").tag(EfficiencyMode.all)
            }
            .disabled(session == nil)
            Divider()
            Button("Boot Command" + ((session?.bootCommand).map { $0.isEmpty ? "…" : ": " + $0 + "…" } ?? "…")) {
                session?.chooseBootCommand()
            }
            .disabled(session == nil)
        }
        CommandMenu("Disk") {
            if let session {
            Group {
                Button("New Blank Hard Disk Image…", action: session.newBlankHardDisk)
                Button("Convert HD to SSD…") { SSDConverter.present(for: session) }
                Button(session.creatingDiskImage ? "Creating Bootable CD Copy…" : "Create Bootable OPENSTEP CD Copy…",
                       action: session.createBootableOpenStepCD)
                    .disabled(session.creatingDiskImage)
                Divider()
                DriveItems(session: session, drive: .cdROM)
                Divider()
                DriveItems(session: session, drive: .floppy)
                Divider()
                DriveItems(session: session, drive: .optical)
            }
            .disabled(session.checkingDisk)
            }
        }
        CommandMenu("Debug") {
            switchItem("Log Status", \.logsStatus)
        }
        CommandGroup(after: .windowSize) {
            ForEach(ScreenSize.windowScales, id: \.self) { percent in
                Toggle("\(percent)% Size", isOn: Binding(get: { session?.windowScale == percent },
                                                          set: { _ in session?.setWindowScale(percent) }))
                    .disabled(!(session?.windowFits(percent) ?? false))
            }
        }
    }
}

/// The folder of the Mac's that NeXTSTEP finds.
struct SharedFolderItems: View {
    let session: EmulatorSession?

    var body: some View {
        if let folder = session?.sharedFolder {
            Text("\u{201C}\(folder.lastPathComponent)\u{201D} is \(SharedFolder.guestPath)")
        } else {
            Text("Not shared")
        }
        Button("Choose Folder…") { session?.chooseSharedFolder() }
        Toggle("Read Only", isOn: Binding(get: { session?.sharedReadOnly ?? false }, set: { session?.sharedReadOnly = $0 }))
        Button("Show in Finder") { if let folder = session?.sharedFolder { NSWorkspace.shared.open(folder) } }
            .disabled(session?.sharedFolder == nil)
        Button("Stop Sharing") { session?.sharedFolder = nil }
            .disabled(session?.sharedFolder == nil)
    }
}

/// Where the NeXT prints to.
struct PrintItems: View {
    let session: EmulatorSession?

    var body: some View {
        let chosen = session?.printing ?? .usual
        ForEach(MacPrinter.all()) { printer in
            item(printer.canPrint ? printer.name : printer.name + " (Needs Ghostscript)", chosen == .printer(printer.queue)) {
                session?.printing = .printer(printer.queue)
            }
            .disabled(!printer.canPrint)
        }
        Divider()
        item(session?.printFolder.map { "Files in \u{201C}\($0.lastPathComponent)\u{201D}" } ?? "Files in \u{201C}\(PrintDestination.usualFolder.lastPathComponent)\u{201D}",
             session?.printFolder != nil) {
            if session?.printFolder == nil { session?.printing = .folder(PrintDestination.usualFolder) }
        }
        Button("Choose Folder…") { session?.choosePrintFolder() }
        Button("Show Printed Files") {
            guard let folder = session?.printFolder else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
        .disabled(session?.printFolder == nil)
    }

    private func item(_ title: String, _ isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in choose() }))
    }
}

/// The CPU choices, for the CPU menu and the toolbar's CPU menu.
enum CPUMenu {
    static func title(_ model: CPUModel) -> String {
        switch model {
        case .m68040: "68040 (25 MHz, Turbo 33 MHz)"
        case .m68060: "68060 (50 MHz, Turbo 66 MHz)"
        }
    }
}

/// The items of one removable drive, for the Disk menu and the drive's toolbar menu.
struct DriveItems: View {
    @ObservedObject var session: EmulatorSession
    let drive: NeXTMachine.Drive

    private static let blankFloppies = zip(["720 KB…", "1.44 MB…", "2.88 MB…"], Floppy.sizes).map { (title: $0, bytes: $1) }

    var body: some View {
        switch drive {
        case .cdROM:
            Button("Insert CD-ROM Image…") {
                guard let image = session.choose("Choose a CD-ROM image, such as an .iso file (read only)",
                                                 in: "Downloads") else { return }
                session.insert(image, in: .cdROM)
            }
            Menu("Use CD-ROM Drive") {
                if session.hostDiscs.isEmpty { Text("No Disc in a Drive of This Mac") }
                ForEach(session.hostDiscs) { disc in
                    Button(disc.name) { session.insert(disc.url, in: .cdROM) }
                }
            }
            Button("Eject CD-ROM") { session.insert(nil, in: .cdROM) }
                .disabled(session.cdURL == nil)
        case .floppy:
            Button("Insert Floppy Disk Image…") { chooseFloppy(writeProtected: false) }
            Button("Insert Floppy Disk Image Write-Protected…") { chooseFloppy(writeProtected: true) }
            Menu("New Blank Floppy Disk") {
                ForEach(Self.blankFloppies, id: \.bytes) { blank in
                    Button(blank.title) { session.insertBlankFloppy(bytes: blank.bytes) }
                }
                Divider()
                ForEach(Self.blankFloppies, id: \.bytes) { blank in
                    Button("Macintosh (HFS) " + blank.title) { session.insertBlankFloppy(bytes: blank.bytes, hfs: true) }
                }
            }
            Button("Insert MacXT Tools Disk") {
                if let tools = EmulatorSession.toolsDisk { session.insert(tools, in: .floppy, locked: true) }
            }
            .disabled(EmulatorSession.toolsDisk == nil)
            Button("Eject Floppy Disk") { session.insert(nil, in: .floppy) }
                .disabled(session.floppyURL == nil)
        case .optical:
            Group {
                Button("Insert Optical Disk Image…") { chooseOptical(writeProtected: false) }
                Button("Insert Optical Disk Image Write-Protected…") { chooseOptical(writeProtected: true) }
                Button("New Blank Optical Disk…") { session.insertBlankOptical() }
            }
            .disabled(session.machine != .cube)
            Button("Eject Optical Disk") { session.insert(nil, in: .optical) }
                .disabled(session.opticalURL == nil)
        }
    }

    private func chooseOptical(writeProtected: Bool) {
        guard let image = session.choose("Choose the image of a 256 MB optical disk" + (writeProtected ? " (read only)" : " (it will be written to)"),
                                         in: "Documents") else { return }
        session.insert(image, in: .optical, locked: writeProtected)
    }

    private func chooseFloppy(writeProtected: Bool) {
        let title = "Choose a floppy disk image of 720 KB, 1.44 MB or 2.88 MB"
            + (writeProtected ? " (read only)" : " (it will be written to)")
        guard let image = session.choose(title, in: "Downloads") else { return }
        session.insert(image, in: .floppy, locked: writeProtected)
    }
}

// MARK: - Window

/// A notice the user is asked to wait on: one to three dots follow it, a new one every
/// half second, the ones not yet shown keeping their place so the text does not move.
private struct WaitingNotice: View {
    let text: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { moment in
            let shown = Int(moment.date.timeIntervalSinceReferenceDate * 2) % 3 + 1
            let dots = { (count: Int) in String(repeating: ".", count: count) }
            Text(text + dots(shown)) + Text(dots(3 - shown)).foregroundStyle(.clear)
        }
    }
}

struct EmulatorView: View {
    @StateObject private var session = EmulatorSession(store: MachineStore.standard)

    var body: some View {
        Group {
            if session.renderer == nil {
                ContentUnavailableView("Metal unavailable", systemImage: "display.trianglebadge.exclamationmark")
            } else {
                MetalScreen(session: session)
            }
        }
        .frame(minWidth: 560, minHeight: 416)
        .toolbar {
            ToolbarItem {
                HStack(spacing: 6) {
                    ForEach(EmulatorSession.DriveLight.allCases.filter { $0 != .optical || session.fitsOpticalDrive }, id: \.self) { light in
                        HStack(spacing: 2) {
                            Circle()
                                .fill(session.litDrives.contains(light) ? Color.green : Color.secondary.opacity(0.3))
                                .frame(width: 7, height: 7)
                            Text(light.rawValue).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.trailing, 14)
                .help("Drive activity: hard disk, CD-ROM, floppy disk and optical disk")
            }
            ToolbarItemGroup {
                Group {
                    Button("Start") {
                        guard session.mayEndMachine(for: .start) else { return }
                        session.askForROMs()
                        session.start()
                    }
                    Button(session.running ? "Pause" : "Resume", action: session.togglePause)
                        .disabled(!session.hasMachine)
                    Button("Reset") { if session.mayEndMachine(for: .reset) { session.reset() } }
                        .disabled(!session.hasMachine)
                    Menu("CPU: " + session.model.rawValue) {
                        Text("Applies on Next Start (Not Reset)")
                        Picker("Processor", selection: $session.model) {
                            ForEach(CPUModel.allCases) { Text(CPUMenu.title($0)).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                    .help("The processor Start builds the machine with: 68040, or the 68060 (a superset of the 68040)")
                    Menu(session.machineName) { MachineItems(session: session) }
                        .help("The machine that Start builds: a ready-made one, or one you saved with its disks")
                    Menu("Startup: " + session.startup.short) {
                        Text("Applies on Start, not Reset")
                        Picker("Startup Volume", selection: $session.startup) {
                            ForEach(StartupDisk.allCases) { Text($0.title).tag($0) }
                        }
                        Text(session.startedVolume)
                    }
                    .help("HD uses the HD image. SSD uses the SSD image. CD-ROM starts from the .iso in the CD-ROM drive (put at SCSI ID 0), Floppy from the disk in the floppy drive.")
                    Menu("HD: " + (session.name(of: session.hardDiskURL) ?? "Choose…")) {
                        Button("Choose Hard Disk Image…") {
                            guard let disk = session.choose("Choose a hard disk image (it will be written to)",
                                                            in: "Documents") else { return }
                            session.hardDiskURL = disk
                        }
                        Button("None (next Start)") { session.hardDiskURL = nil }
                    }
                    Menu("SSD: " + (session.name(of: session.ssdURL) ?? "None")) {
                        Button("Choose SSD Image…") {
                            guard let disk = session.choose("Choose an SSD image, such as the ssd.img of the SSD converter (it will be written to)",
                                                            in: "Documents") else { return }
                            session.selectSSDImage(disk)
                        }
                        Toggle("Read Only (next Start)", isOn: $session.ssdReadOnly)
                        Button("None (next Start)") { session.ssdURL = nil }
                    }
                    .help("A disk without SCSI in between. Start from one that the SSD converter made with Startup: SSD; as a second disk it needs MacXT's driver in the guest. Changes apply on the next Start.")
                    Menu(session.cdName ?? "CD-ROM…") { DriveItems(session: session, drive: .cdROM) }
                        .help("CD-ROM drive: an image file or a disc in one of this Mac's drives")
                    Menu(session.name(of: session.floppyURL) ?? "Floppy…") { DriveItems(session: session, drive: .floppy) }
                        .help("Floppy disk drive: an image file of 720 KB, 1.44 MB or 2.88 MB")
                    if session.fitsOpticalDrive {
                        Menu(session.name(of: session.opticalURL) ?? "Optical…") { DriveItems(session: session, drive: .optical) }
                            .help("The NeXTcube's optical disk drive: the image of a 256 MB disk")
                    }
                }
                .disabled(session.checkingDisk)
            }
            ToolbarItem { Spacer() }
            ToolbarItem {
                if let notice = session.notice {
                    Group {
                        if notice == EmulatorSession.shutdownNotice || notice == EmulatorSession.firstAidNotice {
                            WaitingNotice(text: notice)
                        } else {
                            Text(notice)
                        }
                    }
                    .font(.callout)
                    .lineLimit(1)
                    .help(notice)
                }
            }
            ToolbarItem {
                if session.mouseCaptured {
                    Text("(esc)ape key exits mouse")
                        .font(.callout)
                        .lineLimit(1)
                }
            }
        }
        .focusedSceneObject(session)
        .sheet(isPresented: $session.managingMachines) { MachineList(session: session) }
        .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
    }
}
