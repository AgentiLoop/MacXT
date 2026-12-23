// Machine setup persistence: ROM kinds, setups, saved machines, presets, the
// user-defaults store and machine menu views, written from CLEANROOM_SPEC.md (Part 7) only.

import AppKit
import GuestScreen
import i860Xp
import MacXTMachine
import N11Clock
import StartupDisk
import NeXTdimension
import SwiftUI

// MARK: - ROM kinds

enum ROMKind: String, CaseIterable, Identifiable {
    case standard, turbo, dimension

    var id: String { rawValue }

    private var wording: (title: String, prompt: String) {
        switch self {
        case .standard:
            ("ROM", "Choose the NeXT ROM for the NeXTcube and the NeXTstation Color (Rev 2.5 v66, 128 KiB)")
        case .turbo:
            ("Turbo ROM", "Choose the NeXT ROM for the Turbo machines (Rev 3.x, such as Rev 3.3 v74)")
        case .dimension:
            ("NeXTdimension EEPROM", "Choose the NeXTdimension board's 128 KiB EEPROM image")
        }
    }

    var title: String { wording.title }
    var prompt: String { wording.prompt }
}

extension MachineType {
    var romKind: ROMKind { isTurbo ? .turbo : .standard }
}

// Raw-string enums: their Codable form is the raw value.
extension EmulatorSession.Screen: Codable {}

// MARK: - Setup records

struct MachineSetup: Codable, Equatable {
    // Declaration order is the memberwise initialiser's argument order.
    var model: CPUModel = .m68040, machine: MachineType = .cube
    var rom: String? = nil, dimension: String? = nil
    var screen: ScreenSize = .standard
    var hardDisk: String? = nil, cd: String? = nil, floppy: String? = nil
    var floppyLocked = false
    var cdDrive = true, network = true, sound = true
    var display: EmulatorSession.Screen = .automatic
    var atcSoundFix: Bool? = nil, networkSpeed: Int? = nil
    var n11: Bool? = nil
    var solidStateDisk: Bool? = nil
    var ssd: String? = nil
    var ssdReadOnly: Bool? = nil
    var startupSSD: Bool? = nil
    var verboseBoot: Bool? = nil
    /// CD-ROM or floppy startup; nil for HD and SSD, which `startupSSD` keeps as before.
    var startup: StartupDisk? = nil
    /// The file that keeps the machine's NVRAM between runs (NVStore); nil: defaults every Start.
    var nvram: String? = nil
    /// The Mac interface the Ethernet is bridged onto (LANBridge); nil: the private network.
    var bridge: String? = nil
    /// The ROM's boot command with kernel arguments ("sd -s"); nil: the Startup menu decides.
    var bootCommand: String? = nil
    /// Run the 68040 as compiled code (M68K's block cache); nil: interpreted, as before.
    var jit: Bool? = nil
    /// Efficiency mode ("off", "060", "all"); nil: the default, the 68060 only.
    var efficiency: String? = nil
    /// Ports of the Mac that lead to the guest ("8023:23 8021:21"); nil: none.
    var forwardedPorts: String? = nil
    /// Where the guest's print jobs go (PrintDestination); nil: MacXT's usual place.
    var printing: String? = nil
    /// The folder the guest finds as /Net/mac/Shared (SharedFolder), and whether it may only read there; nil: none.
    var shared: String? = nil, sharedReadOnly: Bool? = nil
    /// false: what is copied stays where it is (SharedClipboard).
    var clipboard: Bool? = nil
    /// Whether the guest may record from the Mac's microphone; nil: yes, once macOS has asked the user.
    var microphone: Bool? = nil
    /// The NeXTcube's optical disk drive: the disk in it, whether that is write-protected, and
    /// whether the drive is there without one.
    var optical: String? = nil
    var opticalLocked: Bool? = nil, opticalDrive: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case model, machine, screen, display
        case rom, dimension, hardDisk, cd, floppy
        case floppyLocked, cdDrive, network, sound
        case atcSoundFix, networkSpeed
        case n11 = "i860Xp"
        case solidStateDisk, ssd, ssdReadOnly, startupSSD, verboseBoot, startup, nvram, bridge, bootCommand, jit, efficiency, forwardedPorts
        case optical, opticalLocked, opticalDrive, microphone, printing, shared, sharedReadOnly, clipboard
    }
}

struct SavedMachine: Codable, Equatable, Identifiable {
    var name: String
    var setup: MachineSetup
    var id: String { name }
}

struct MachinePreset: Equatable, Identifiable {
    let name: String
    let model: CPUModel
    let machine: MachineType
    let dimension: Bool
    var id: String { name }

    private init(_ machine: MachineType, _ name: String, withDimension: Bool = false) {
        self.name = withDimension ? name + " Dimension" : name
        self.model = .m68040
        self.machine = machine
        self.dimension = withDimension
    }

    static let all: [MachinePreset] = [
        .init(.cube, "NeXTcube"),
        .init(.cube, "NeXTcube", withDimension: true),
        .init(.cubeTurbo, "NeXTcube Turbo"),
        .init(.cubeTurbo, "NeXTcube Turbo", withDimension: true),
        .init(.colorStation, "NeXTstation Color"),
        .init(.colorStationTurbo, "NeXTstation Turbo Color"),
    ]
}

// MARK: - Persistence

/// A JSON-shaped property-list slot in the user defaults.
private struct DefaultsSlot<Value: Codable> {
    let defaults: UserDefaults
    let key: String

    func read() -> Value? {
        guard let stored = defaults.object(forKey: key),
              JSONSerialization.isValidJSONObject(stored),
              let json = try? JSONSerialization.data(withJSONObject: stored) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: json)
    }

    func write(_ value: Value?) {
        let plist = value
            .flatMap { try? JSONEncoder().encode($0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) }
        defaults.set(plist, forKey: key)
    }
}

struct MachineStore {
    let defaults: UserDefaults

    private static let appDomain = "com.agentiloop.MacXT"

    static var standard: MachineStore {
        if Bundle.main.bundleIdentifier == appDomain { return MachineStore(defaults: .standard) }
        return MachineStore(defaults: UserDefaults(suiteName: appDomain) ?? .standard)
    }

    var roms: [ROMKind: URL] {
        get {
            guard let table = defaults.dictionary(forKey: "ROMs") as? [String: String] else { return [:] }
            var found: [ROMKind: URL] = [:]
            for (raw, path) in table {
                if let kind = ROMKind(rawValue: raw) { found[kind] = URL(fileURLWithPath: path) }
            }
            return found
        }
        nonmutating set {
            var table: [String: String] = [:]
            newValue.forEach { table[$0.key.rawValue] = $0.value.path }
            defaults.set(table, forKey: "ROMs")
        }
    }

    var last: SavedMachine? {
        get { DefaultsSlot<SavedMachine>(defaults: defaults, key: "LastMachine").read() }
        nonmutating set { DefaultsSlot<SavedMachine>(defaults: defaults, key: "LastMachine").write(newValue) }
    }

    var machines: [SavedMachine] {
        get { DefaultsSlot<[SavedMachine]>(defaults: defaults, key: "Machines").read() ?? [] }
        nonmutating set { DefaultsSlot<[SavedMachine]>(defaults: defaults, key: "Machines").write(newValue) }
    }
}

// MARK: - Session operations

private struct Identity: Equatable {
    let model: CPUModel
    let machine: MachineType
    let withDimension: Bool
}

private extension MachineSetup {
    var identity: Identity { Identity(model: model, machine: machine, withDimension: dimension != nil) }
}

private extension MachinePreset {
    var identity: Identity { Identity(model: model, machine: machine, withDimension: dimension) }
}

private func tidy(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
}

extension EmulatorSession {
    private var identity: Identity { Identity(model: model, machine: machine, withDimension: dimensionURL != nil) }

    var savedMachine: SavedMachine? {
        machines.first { $0.name == savedName && $0.setup.identity == identity }
    }

    /// A ready-made machine is a board; the processor is chosen apart from it (the CPU menu),
    /// so a preset counts as selected whichever processor is chosen.
    func isSelected(_ preset: MachinePreset) -> Bool {
        savedMachine == nil
            && Identity(model: model, machine: preset.machine, withDimension: preset.dimension) == identity
    }

    var machineName: String {
        savedMachine?.name
            ?? MachinePreset.all.first(where: isSelected)?.name
            ?? machine.rawValue + (dimensionURL != nil ? " Dimension" : "")
    }

    /// The board of `preset`; the processor stays as the CPU menu has it.
    func select(_ preset: MachinePreset) {
        savedName = nil
        machine = preset.machine
        dimensionURL = preset.dimension ? roms[.dimension] : nil
    }

    func select(_ saved: SavedMachine) {
        setup = saved.setup
        savedName = saved.name
    }

    func save(named raw: String) {
        guard let name = tidy(raw), validateSSDForSaving() else { return }
        let entry = SavedMachine(name: name, setup: setup)
        if let slot = machines.firstIndex(where: { $0.name == name }) {
            machines[slot] = entry
        } else {
            machines.append(entry)
        }
        savedName = name
    }

    func rename(_ saved: SavedMachine, to raw: String) {
        guard let name = tidy(raw),
              machines.allSatisfy({ $0.name != name }),
              let slot = machines.firstIndex(of: saved) else { return }
        machines[slot].name = name
        if savedName == saved.name { savedName = name }
    }

    func delete(_ saved: SavedMachine) {
        machines.removeAll { $0 == saved }
        if savedName == saved.name { savedName = nil }
    }

    func setROM(_ url: URL, for kind: ROMKind) {
        roms[kind] = url
        switch kind {
        case machine.romKind: romURL = url
        case .dimension where dimensionURL != nil: dimensionURL = url
        default: break
        }
    }

    func setBoard(_ installed: Bool) {
        guard installed else {
            dimensionURL = nil
            return
        }
        dimensionURL = roms[.dimension]
        askForROMs(dimension: true)
    }

    func askForROMs(dimension: Bool = false) {
        let kind = machine.romKind
        romURL = romURL ?? roms[kind]
        if romURL == nil { chooseROM(for: kind) }
        guard dimension, dimensionURL == nil else { return }
        if chooseROM(for: .dimension) { dimensionURL = roms[.dimension] }
    }

    @discardableResult
    func chooseROM(for kind: ROMKind) -> Bool {
        guard let picked = choose(kind.prompt, in: "Downloads") else { return false }
        setROM(picked, for: kind)
        return true
    }

    func pick(_ preset: MachinePreset) {
        select(preset)
        askForROMs(dimension: preset.dimension)
    }

    func saveCurrent() {
        let entry = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        entry.stringValue = savedMachine?.name ?? "My \(machineName)"
        let alert = NSAlert()
        alert.messageText = "Save this machine as"
        alert.informativeText = "The machine, its ROM and disks and the Machine menu's settings are saved under this name, and the Machine menu lists it."
        alert.accessoryView = entry
        alert.window.initialFirstResponder = entry
        ["Save", "Cancel"].forEach { alert.addButton(withTitle: $0) }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        save(named: entry.stringValue)
    }
}

// MARK: - Menus

struct MachineItems: View {
    @ObservedObject var session: EmulatorSession

    private func check(_ label: String, on: @escaping @MainActor @Sendable () -> Bool, act: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        Toggle(label, isOn: Binding(get: on, set: act))
    }

    var body: some View {
        ForEach(MachinePreset.all) { preset in
            check(preset.name, on: { session.isSelected(preset) }, act: { _ in session.pick(preset) })
        }
        Section("My Machines") {
            ForEach(session.machines) { saved in
                check(saved.name, on: { session.savedMachine == saved }, act: { _ in session.select(saved) })
            }
            Button("Save Current as…", action: session.saveCurrent)
            Button("Manage Machines…") { session.managingMachines = true }
                .disabled(session.machines.isEmpty)
        }
        Menu("ROM Files") {
            ForEach(ROMKind.allCases) { kind in
                let file = session.name(of: session.roms[kind]) ?? "Choose…"
                Button(kind.title + ": " + file) { session.chooseROM(for: kind) }
            }
        }
        Menu("Custom") {
            Picker("Board", selection: $session.machine) {
                ForEach(MachineType.allCases) { Text($0.rawValue).tag($0) }
            }
            check("NeXTdimension Board", on: { session.dimensionURL != nil }, act: session.setBoard)
            Text(N11Clock.name(megahertz: session.i860Megahertz))
                .disabled(session.dimensionURL == nil)
        }
    }
}

// MARK: - Manage Machines sheet

struct MachineList: View {
    @ObservedObject var session: EmulatorSession
    @Environment(\.dismiss) private var dismiss

    private func boardLabel(_ setup: MachineSetup) -> String {
        setup.machine.rawValue + (setup.dimension != nil ? " Dimension (i860 XP)" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("My Machines").font(.headline)
            if session.machines.isEmpty {
                Text("No machines are saved.").foregroundStyle(.secondary)
            }
            ForEach(session.machines) { saved in
                HStack {
                    RenameField(start: saved.name) { session.rename(saved, to: $0) }
                    Text(boardLabel(saved.setup)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Delete") { session.delete(saved) }
                }
            }
            HStack {
                Text("Press Return to rename.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding()
        .frame(width: 520)
    }
}

private struct RenameField: View {
    @State private var text: String
    private let commit: (String) -> Void

    init(start: String, commit: @escaping (String) -> Void) {
        _text = State(initialValue: start)
        self.commit = commit
    }

    var body: some View {
        TextField("Name", text: $text)
            .frame(width: 220)
            .onSubmit { commit(text) }
    }
}
