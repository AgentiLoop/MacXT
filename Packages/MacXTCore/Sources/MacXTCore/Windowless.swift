// `--windowless`: a NeXT machine run from the command line with no window, for a set number
// of guest instructions or a script of input, writing the guest's screen to PNG files.

import CoreGraphics
import EmulatorAudio
import EmulatorMedia
import Foundation
import GuestScreen
import i860Xp
import ImageIO
import LANBridge
import M68K
import MacXTMachine
import MC68HC68T1Clock
import N11Clock
import NVStore
import NeXTdimension
import PostScriptPrinting
import SharedFolder
import PVBlock
import SCSITargetKit
import StartupDisk
import UserModeNetwork

struct Windowless {
    /// A command line or script the run cannot follow, or a file it cannot use.
    struct Refusal: Error {
        let words: String
    }

    /// One line of a script.
    enum Command: Equatable {
        /// Run the guest for this many milliseconds of its own time.
        case wait(milliseconds: Int)
        case move(dx: Int, dy: Int)
        case button(left: Bool, down: Bool)
        case key(UInt8, modifiers: UInt8, down: Bool)
        case power
        case snap(String)
    }

    /// How a run ended, and the process's exit status for it.
    enum Ending: Equatable {
        case budget, script, poweredOff, diagnostic
        case halted(String)

        var status: Int32 {
            if case .halted = self { return 2 }
            return 0
        }
    }

    let machine: NeXTMachine
    let budget: Int?
    let screenshot: String?
    let script: [Command]
    /// NVStore file: read at the start, written at the end of the run.
    let nvram: URL?
    private var bridge: BPFLink?
    /// The private network, there only for `--forward-port`, `--print-folder` and `--share`: its replies carry the Mac's time.
    private var network: UserNetwork?
    let diagnostics: WindowlessDiagnostics
    private let recording: SoundRecording?

    // MARK: - Reading the command line

    @MainActor init(arguments: [String]) throws {
        func value(_ flag: String) -> String? {
            guard let at = arguments.firstIndex(of: flag) else { return nil }
            return arguments.indices.contains(at + 1) ? arguments[at + 1] : nil
        }
        func file(_ flag: String) throws -> URL? {
            guard arguments.contains(flag) else { return nil }
            guard let path = value(flag), !path.hasPrefix("--") else { throw Refusal(words: "\(flag) requires a path") }
            guard FileManager.default.fileExists(atPath: path) else { throw Refusal(words: "\(flag): \(path) does not exist") }
            return URL(fileURLWithPath: path)
        }
        let has = { (flag: String) in arguments.contains(flag) }
        if has("--i860"), value("--i860")?.lowercased() != "xp" {
            throw Refusal(words: "--i860 supports only xp. The clock follows the CPU setting.")
        }
        diagnostics = try WindowlessDiagnostics(arguments: arguments)

        guard let rom = try file("--rom") else { throw Refusal(words: "--windowless requires --rom PATH") }
        if has("--instructions") {
            guard let count = value("--instructions").flatMap({ Int($0) }), count > 0 else {
                throw Refusal(words: "--instructions must be a positive integer")
            }
            budget = count
        } else {
            budget = nil
        }
        if let path = try file("--script") {
            do {
                script = try Self.commands(in: String(contentsOf: path, encoding: .utf8))
            } catch let refusal as Refusal {
                throw Refusal(words: "\(path.path): \(refusal.words)")
            }
        } else {
            script = []
        }
        guard budget != nil || has("--script") else {
            throw Refusal(words: "--windowless requires --instructions N, --script PATH or both")
        }
        if has("--screenshot") {
            guard let path = value("--screenshot"), !path.hasPrefix("--") else { throw Refusal(words: "--screenshot requires a path") }
            screenshot = path
        } else {
            screenshot = nil
        }

        let screen = try value("--screen").map { option in
            guard let size = ScreenSize.all.first(where: { $0.option == option }) else {
                throw Refusal(words: "--screen must be one of " + ScreenSize.all.map(\.option).joined(separator: ", "))
            }
            return size
        } ?? .standard

        let startup = try value("--startup").map { option in
            guard let disk = StartupDisk(option: option) else {
                throw Refusal(words: "--startup must be hd, ssd, cd (or iso) or floppy")
            }
            return disk
        } ?? .hd
        let ssd = try file("--pv-disk")
        if startup == .ssd, let problem = SSDStart.problem(ssd: ssd, readOnly: has("--pv-read-only")) { throw Refusal(words: problem) }

        var targets: [Int: SCSITarget] = [:]
        do {
            let hd = startup == .ssd ? ssd : try file("--hd")
            let disc = try file("--cd")
            let ids = startup.scsiIDs(hardDisk: hd != nil, cdROM: !has("--no-cd-drive") || disc != nil)
            if let hd, let id = ids.hardDisk { targets[id] = try SCSITarget(writableDisk: hd) }
            if let id = ids.cdROM {
                targets[id] = try SCSITarget(cdROMDrive: disc.map { try SessionDiskActions.media(at: $0, for: .cdROM) })
            }
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw Refusal(words: "Could not attach a disk: \(error)")
        }
        // A fixed clock makes runs repeatable: the guest reads no host time at all.
        var clock: Int?
        if has("--clock") {
            guard let seconds = value("--clock").flatMap({ Int($0) }), seconds >= 0 else {
                throw Refusal(words: "--clock must be a time in seconds since 1970")
            }
            clock = seconds
        }
        let now = clock ?? Int(Date().timeIntervalSince1970)
        for id in targets.keys { targets[id]?.clockTime = now }

        let optical = has("--optical") || has("--optical-drive")
        guard !optical || !has("--color") && !has("--turbo") else {
            throw Refusal(words: "Only the NeXTcube (no --color, no --turbo) has an optical disk drive")
        }
        let board = try file("--dimension").map { try Data(contentsOf: $0) }
        do {
            machine = try NeXTMachine(rom: Data(contentsOf: rom), model: value("--cpu").flatMap(CPUModel.init(rawValue:)) ?? .m68040,
                                      machine: MachineType(color: has("--color"), turbo: has("--turbo")),
                                      screen: board == nil ? screen : .standard, scsiTargets: targets,
                                      dimensionROM: board, dimensionScreen: screen, floppyDrive: true, opticalDrive: optical)
            if let ssd {
                machine.pvBlock = try PVBlockDevice(url: ssd, writable: !has("--pv-read-only"), locking: startup != .ssd)
            }
            if let board = machine.dimension {
                N11Clock.fit(board)
            }
            if let floppy = try file("--floppy") {
                try machine.insert(SessionDiskActions.media(at: floppy, for: .floppy, locked: has("--floppy-locked")), in: .floppy)
            }
            if let disk = try file("--optical") {
                try machine.insert(SessionDiskActions.media(at: disk, for: .optical, locked: has("--optical-locked")), in: .optical)
            }
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw Refusal(words: "Could not build the machine: \(error)")
        }
        if let clock { machine.clockSeconds = clock }
        machine.atcFrameCountsEnabled = !has("--no-atc-fix")
        machine.nativeDSP56003 = has("--dsp56003")
        if let url = try file("--sound-input") {
            do { machine.soundSource = try RecordedSound(file: url) } catch { throw Refusal(words: "--sound-input: \(error.localizedDescription)") }
        }
        if has("--sound-output") {
            guard let path = value("--sound-output"), !path.hasPrefix("--") else { throw Refusal(words: "--sound-output requires a path") }
            do { recording = try SoundRecording(file: URL(fileURLWithPath: path)) } catch { throw Refusal(words: "--sound-output: \(error.localizedDescription)") }
            machine.soundSink = recording?.buffer
        } else {
            recording = nil
        }
        if has("--nvram") {
            guard let path = value("--nvram"), !path.hasPrefix("--") else { throw Refusal(words: "--nvram requires a path") }
            nvram = URL(fileURLWithPath: path)
        } else {
            nvram = nil
        }
        let kept = nvram.flatMap { NVStore.load($0) }
        if let kept { machine.clockRAM = kept }
        if let command = value("--boot-command") {
            if let problem = BootCommand.problem(command) { throw Refusal(words: "--boot-command: " + problem) }
            machine.bootCommand = command
        } else if kept == nil || startup != .hd {
            machine.bootDrive = startup.bootDrive
        }
        if has("--bridge") {
            guard let interface = value("--bridge"), !interface.hasPrefix("--") else { throw Refusal(words: "--bridge requires an interface") }
            do {
                let link = try BPFLink(interface: interface, address: [UInt8](try Data(contentsOf: rom)[8..<14]))
                machine.network = link
                bridge = link
            } catch {
                throw Refusal(words: error.localizedDescription)
            }
        } else {
            bridge = nil
        }
        if has("--forward-port") || has("--print-folder") || has("--share") {
            guard bridge == nil else { throw Refusal(words: "--forward-port, --print-folder and --share need the private network, which --bridge replaces") }
            let gateway = UserNetwork()
            if has("--print-folder") {
                guard let folder = value("--print-folder"), !folder.hasPrefix("--") else { throw Refusal(words: "--print-folder requires a path") }
                gateway.attach(GuestPrinter(.folder(URL(fileURLWithPath: folder, isDirectory: true))))
            }
            if has("--share") {
                gateway.attach(SharedFolder(try EmulatorSession.folderToShare(value("--share")).get(), isReadOnly: has("--share-read-only")))
            }
            if has("--forward-port") {
                guard let ports = ForwardedPort.list(value("--forward-port") ?? ""), !ports.isEmpty else {
                    throw Refusal(words: "--forward-port: " + ForwardedPort.help)
                }
                do { try ports.forEach(gateway.forward) } catch { throw Refusal(words: error.localizedDescription) }
            }
            machine.network = gateway
            network = gateway
        } else {
            network = nil
        }
        machine.runsHostRoutines = !has("--no-host-routines")
        guard let efficiency = EfficiencyMode(rawValue: value("--efficiency") ?? EfficiencyMode.mc68060.rawValue) else {
            throw Refusal(words: "--efficiency must be off, 060 or all")
        }
        machine.efficient = efficiency.applies(to: machine.model)
        if has("--jit") {
            machine.blocks = MC68040BlockCache()
            if machine.blocks == nil { print("JIT: not available on this host; interpreting") }
        }
        let diagnostics = diagnostics
        if diagnostics.traceRegisters {
            machine.registerAccessObserver = { diagnostics.record($0) }
        }
        if diagnostics.stopAddress != nil || !diagnostics.loggedAddresses.isEmpty {
            machine.beforeInstruction = { [weak machine] registers, instruction in
                guard let machine else { return false }
                return diagnostics.visit(pc: machine.programCounter, instruction: instruction, registers: registers)
            }
        }
        if diagnostics.enabled { print("Diagnostics: interpreted single steps; JIT, host routines and idle skipping bypassed.") }
    }

    /// The commands of a script: one a line, words separated by spaces, `#` to the end of a
    /// line is a comment. Key codes and modifier bytes are hexadecimal.
    static func commands(in text: String) throws -> [Command] {
        var commands: [Command] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let words = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let verb = words.first else { continue }
            let refusal = Refusal(words: "line \(index + 1): cannot read \"\(line.trimmingCharacters(in: .whitespaces))\"")
            let numbers = words.dropFirst().map { Int($0) }
            func hex(_ at: Int) -> UInt8? {
                guard words.indices.contains(at) else { return nil }
                let digits = words[at].hasPrefix("0x") ? String(words[at].dropFirst(2)) : words[at]
                return UInt8(digits, radix: 16)
            }
            switch (verb, words.count) {
            case ("wait", 2):
                guard let count = numbers[0], count >= 0 else { throw refusal }
                commands.append(.wait(milliseconds: count))
            case ("move", 3):
                guard let dx = numbers[0], let dy = numbers[1] else { throw refusal }
                commands.append(.move(dx: dx, dy: dy))
            case ("down", 1), ("up", 1), ("rdown", 1), ("rup", 1):
                commands.append(.button(left: !verb.hasPrefix("r"), down: verb.hasSuffix("down")))
            case ("keydown", 2...3), ("keyup", 2...3), ("key", 2...3):
                guard let code = hex(1) else { throw refusal }
                let modifiers = words.count == 3 ? hex(2) : 0
                guard let modifiers else { throw refusal }
                if verb != "keyup" { commands.append(.key(code, modifiers: modifiers, down: true)) }
                if verb != "keydown" { commands.append(.key(code, modifiers: modifiers, down: false)) }
            case ("power", 1): commands.append(.power)
            case ("snap", 2):
                commands.append(.snap(words[1]))
            default:
                throw refusal
            }
        }
        return commands
    }

    // MARK: - Running

    private struct Stopped: Error {
        let ending: Ending
    }

    /// Runs the script, then the rest of the budget; prints what happened and answers how
    /// it ended.
    func run() -> Ending {
        let started = ProcessInfo.processInfo.systemUptime
        var ending = Ending.script
        do {
            for command in script {
                switch command {
                case let .wait(milliseconds):
                    try advance(by: machine.instructions(forMicroseconds: milliseconds * 1000))
                case let .move(dx, dy): machine.mouseMove(dx: dx, dy: dy)
                case let .button(left, down): machine.mouseButton(left: left, down: down)
                case let .key(code, modifiers, down): machine.key(code, modifiers: modifiers, down: down)
                case .power: machine.pressPowerKey()
                case let .snap(path): write(to: path)
                }
            }
            if let budget {
                try advance(by: budget - machine.instructions)
                ending = .budget
            }
        } catch let stop as Stopped {
            ending = stop.ending
        } catch {
            ending = .halted(String(describing: error))
        }
        let seconds = ProcessInfo.processInfo.systemUptime - started
        switch ending {
        case .budget: print("Instruction budget used up.")
        case .script: print("Script finished.")
        case .poweredOff: print("The guest switched the machine off.")
        case .diagnostic: print("Stopped before the selected PC.")
        case let .halted(reason): print("Halted: \(reason)")
        }
        let done = machine.instructions
        print(String(format: "%ld instructions (%.2f guest seconds) in %.2f host seconds, %.1f million a second; PC=$%08X",
                     done, Double(done) / Double(machine.instructionsPerSecond), seconds,
                     Double(done) / max(seconds, 1e-9) / 1_000_000, machine.programCounter))
        print(machine.registerSnapshot.description)
        print("CPU: \(machine.coreDescription)")
        let input = machine.inputStatistics
        print("Input consumed by guest: \(input.keyboard) keyboard words, \(input.mouse) mouse words.")
        if diagnostics.traceRegisters {
            print("CPU motherboard register accesses (first instruction, PC, direction, address, width, count):")
            for line in diagnostics.report { print(line) }
        }
        if machine.efficient {
            print("Efficiency: \(machine.delayInstructionsPassed) delay-loop instructions passed over as device time")
        }
        if let blocks = machine.blocks {
            print(String(format: "JIT: %ld blocks compiled, %ld runs, %ld instructions (%.1f%%), of which %ld compiled (%.1f%%) and %ld run by the interpreter from a block",
                         blocks.compiled, blocks.runs, blocks.instructions, Double(blocks.instructions) * 100 / Double(max(1, done)),
                         blocks.instructions - blocks.interpreted,
                         Double(blocks.instructions - blocks.interpreted) * 100 / Double(max(1, done)), blocks.interpreted))
            if blocks.chaining { print("JIT: \(blocks.chained) of the runs entered straight from the block before") }
        }
        if let screenshot { write(to: screenshot) }
        if let nvram {
            do { try NVStore.save(machine.clockRAM, to: nvram) } catch { print("NVRAM not saved: \(error.localizedDescription)") }
        }
        if let recording {
            do {
                try recording.save()
                print(String(format: "Sound written: %.2f seconds", recording.seconds))
            } catch { print("Sound not saved: \(error.localizedDescription)") }
        }
        if let bridge { print("Bridged to \(bridge.interface): \(bridge.counts.sent) frames sent, \(bridge.counts.received) received.") }
        bridge?.stop()
        network?.stop()
        return ending
    }

    /// Runs `count` more instructions, or as many as are left of the budget.
    private func advance(by count: Int) throws {
        let end = min(machine.instructions + max(0, count), budget ?? .max)
        let start = (at: machine.instructions, time: ProcessInfo.processInfo.systemUptime)
        // Somebody on the Mac talks to the guest: no faster than its own time, or its patience
        // with a login or a lost packet is over at once.
        let slice = network != nil ? machine.instructionsPerSecond / 2000 : recording != nil ? machine.instructionsPerSecond / 4 : 10_000_000
        while machine.instructions < end {
            let before = machine.instructions
            if network != nil {
                let due = start.time + Double(before - start.at) / Double(machine.instructionsPerSecond)
                Thread.sleep(forTimeInterval: max(0, due - ProcessInfo.processInfo.systemUptime))
            }
            do {
                try machine.run(instructions: min(end - before, slice), skippingIdle: true)
            } catch let error as RTCSerial.Unsupported where error == .powerDown {
                throw Stopped(ending: .poweredOff)
            }
            recording?.drain()
            if diagnostics.stopped { throw Stopped(ending: .diagnostic) }
            if machine.instructions == before { throw Stopped(ending: .halted("CPU stopped")) }
        }
        if let budget, machine.instructions >= budget, count > 0 { throw Stopped(ending: .budget) }
    }

    // MARK: - Pictures

    /// The CPU board's screen to `path`; with a NeXTdimension board, the board's screen too,
    /// to the same name with "-dimension" before the extension.
    private func write(to path: String) {
        let screen = machine.screen
        report(Self.writePNG(machine.rgbaFrame(), width: screen.width, height: screen.height, to: path), path)
        guard let slot = machine.dimension else { return }
        let board = slot.board
        let bytes = board.rowPixels * board.screen.height * 4
        let vram = board.withVideoMemory { [UInt8]($0.prefix(bytes)) }
        let picture = DimensionBoard.rgba(vram: vram, enabled: board.displayEnabled, screen: board.screen)
        let url = URL(fileURLWithPath: path)
        let named = url.deletingPathExtension().path + "-dimension." + (url.pathExtension.isEmpty ? "png" : url.pathExtension)
        report(Self.writePNG(picture, width: board.screen.width, height: board.screen.height, to: named), named)
    }

    private func report(_ written: Bool, _ path: String) {
        print(written ? "Screenshot written: \(path) at \(machine.instructions) instructions" : "Screenshot failed: \(path)")
    }

    /// RGBA pixels, alpha ignored, as a PNG file.
    static func writePNG(_ rgba: [UInt8], width: Int, height: Int, to path: String) -> Bool {
        guard width > 0, height > 0, rgba.count >= width * height * 4,
              let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file)
    }
}
