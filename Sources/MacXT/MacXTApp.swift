import AppKit
import Combine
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
            .defaultSize(width: 1120, height: 930)
    }
}

@MainActor
final class EmulatorSession: ObservableObject {
    @Published var model: CPUModel = .m68040
    @Published var status = "Load a non-turbo NeXT ROM. Device emulation is not yet complete."
    @Published var running = false
    @Published var loaded = false
    @Published var pixels = [UInt8](repeating: 255, count: NeXTBus.videoWidth * NeXTBus.videoHeight * 4)
    let renderer: MetalDisplay?
    private var machine: NeXTMachine?

    init() {
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw DisplayError.resource("Metal device") }
            renderer = try MetalDisplay(device: device)
        } catch {
            renderer = nil
            status = "Metal initialization failed: \(error)"
        }
    }

    func loadROM() {
        running = false
        let panel = NSOpenPanel()
        panel.title = "Choose a 64 or 128 KiB non-turbo NeXT ROM"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/NeXTROMS")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            machine = try NeXTMachine(rom: Data(contentsOf: url), model: model)
            loaded = true
            refresh("Loaded \(url.lastPathComponent)")
        } catch {
            machine = nil
            loaded = false
            status = String(describing: error)
        }
    }

    func reset() {
        running = false
        do { try machine?.reset(); refresh("CPU reset (RAM retained)") }
        catch { status = String(describing: error) }
    }

    func advance(_ count: Int) {
        guard let machine else { return }
        do {
            try machine.run(instructions: count)
            if machine.cpu.isStopped { running = false }
            refresh(machine.cpu.isStopped ? "CPU stopped; interrupt devices not implemented" : "Paused/running diagnostic execution")
        } catch {
            running = false
            refresh("Halted: \(error)")
        }
    }

    private func refresh(_ message: String) {
        guard let machine else { return }
        pixels = machine.bus.rgbaFrame()
        status = String(format: "%@ | %d instructions | PC $%08X", message, machine.instructions, machine.cpu.programCounter)
    }
}

struct EmulatorView: View {
    @StateObject private var session = EmulatorSession()
    @State private var outputSize = "1120 × 832"
    private let tick = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("CPU", selection: $session.model) {
                    ForEach(CPUModel.allCases) { model in Text(model.rawValue).tag(model) }
                }.frame(width: 150).disabled(session.loaded)
                Button("Load ROM…") { session.loadROM() }
                Button("Reset") { session.reset() }.disabled(!session.loaded)
                Button("Step") { session.advance(1) }.disabled(!session.loaded || session.running)
                Button(session.running ? "Pause" : "Run") { session.running.toggle() }.disabled(!session.loaded)
                Spacer()
                Picker("Host size", selection: $outputSize) {
                    Text("1024 × 768").tag("1024 × 768")
                    Text("1120 × 832").tag("1120 × 832")
                    Text("1440 × 1080").tag("1440 × 1080")
                    Text("1920 × 1080").tag("1920 × 1080")
                }.frame(width: 220)
            }
            if let renderer = session.renderer {
                MetalScreen(renderer: renderer, pixels: session.pixels)
                    .frame(minWidth: 640, minHeight: 475)
            } else {
                ContentUnavailableView("Metal unavailable", systemImage: "display.trianglebadge.exclamationmark")
            }
            Text(session.status).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Guest: 1120 × 832 monochrome. Host resizing does not change the guest video mode. 68000/68020 are experimental CPU selections. NeXTSTEP boot is not yet supported.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .onReceive(tick) { _ in if session.running { session.advance(1000) } }
        .onChange(of: outputSize) { _, size in
            let dimensions = size.components(separatedBy: " × ").compactMap(Double.init)
            if dimensions.count == 2 {
                NSApplication.shared.keyWindow?.setContentSize(NSSize(width: dimensions[0] + 20, height: dimensions[1] + 100))
            }
        }
    }
}
