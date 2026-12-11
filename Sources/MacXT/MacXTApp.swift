// Clean-room MacXT entry point (--cpu, --web-host, --probe-rom), SwiftUI scene, menus and
// toolbar, written from CLEANROOM_SPEC.md (8.1-8.3) only.

import GuestBrowserHost
import I860
import Intel82077
import MB8795Ethernet
import NeXTdimension
import SCSITargetKit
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
            Menu("i860") {
                Text("Applies on Next Start (Not Reset)")
                Picker("Model", selection: Binding(get: { session?.i860Model ?? .xr }, set: { session?.i860Model = $0 })) {
                    Text("XR").tag(I860Model.xr)
                    Text("XP").tag(I860Model.xp)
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

