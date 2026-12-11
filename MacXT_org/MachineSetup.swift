import AppKit
import NeXTdimension
import SwiftUI

// What MacXT remembers, and the machines to pick from.
//
// - The window opens with the setup it had last (`MachineSetup`, in the user defaults)
//   and waits for Start. A window opened with options on the command line has what they
//   say and no more, and changes nothing that is remembered.
// - A ROM is chosen once for each kind of board (`ROMKind`). Picking a machine then
//   picks its ROM.
// - The Machine menu lists the ready-made machines (`MachinePreset`) and the ones the
//   user saved by name, each with its disks and settings (`SavedMachine`).

/// The ROM images a machine can need. Every non-turbo board takes the same ROM, every
/// turbo board another, and a NeXTdimension board has its own EEPROM.
enum ROMKind: String, CaseIterable, Identifiable {
    case standard, turbo, dimension
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "ROM"
        case .turbo: "Turbo ROM"
        case .dimension: "NeXTdimension EEPROM"
        }
    }

    /// What the open panel asks for.
    var prompt: String {
        switch self {
        case .standard: "Choose the NeXT ROM for the NeXTcube and the NeXTstation Color (Rev 2.5 v66, 128 KiB)"
        case .turbo: "Choose the NeXT ROM for the Turbo machines (Rev 3.x, such as Rev 3.3 v74)"
        case .dimension: "Choose the NeXTdimension board's 128 KiB EEPROM image"
        }
    }
}

extension MachineType {
    var romKind: ROMKind { isTurbo ? .turbo : .standard }
}

extension CPUModel: Codable {}
extension MachineType: Codable {}
extension EmulatorSession.Screen: Codable {}

/// Everything that is chosen before Start. Files are paths.
struct MachineSetup: Codable, Equatable {
    var model = CPUModel.m68040
    var machine = MachineType.cube
    var rom: String?
    /// The NeXTdimension board's EEPROM image; nil without the board.
    var dimension: String?
    var screen = ScreenSize.standard
    var hardDisk: String?
    var cd: String?
    var floppy: String?
    var floppyLocked = false
    var realSpeed = false
    var cdDrive = true
    var network = true
    var sound = true
    var display = EmulatorSession.Screen.automatic
    /// Machine > ATC Sound Fix (`ATCFrameCounts`). Optional so that setups saved before it
    /// still read back; nil is on.
    var atcSoundFix: Bool?
    /// Machine > Network Speed in megabits a second (`Ethernet.speeds`). Optional like
    /// the last; nil is 10.
    var networkSpeed: Int?
    /// Machine > Super Charger: 2 or 4 (`MachineSpeed`). Optional like the last; nil is off.
    var superCharger: Int?

    private enum CodingKeys: String, CodingKey {
        case model, machine, rom, dimension, screen, hardDisk, cd, floppy, floppyLocked
        case realSpeed, cdDrive, network, sound, display, atcSoundFix, networkSpeed
        // Keep the stored key so existing setups and older versions remain compatible.
        case superCharger = "superTurbo"
    }
}

/// A setup under the name the user gave it.
struct SavedMachine: Codable, Equatable, Identifiable {
    var name: String
    var setup: MachineSetup
    var id: String { name }
}

/// A ready-made machine: the processor, the board, and whether a NeXTdimension board is
/// in it. Its ROM is the one chosen for that kind of board; disks, screen size and the
/// Machine menu's settings stay as they are.
struct MachinePreset: Equatable, Identifiable {
    let name: String
    let model: CPUModel
    let machine: MachineType
    let dimension: Bool
    var id: String { name }

    static let all = [
        MachinePreset(name: "NeXTcube", model: .m68040, machine: .cube, dimension: false),
        MachinePreset(name: "NeXTcube with NeXTdimension", model: .m68040, machine: .cube, dimension: true),
        MachinePreset(name: "NeXTcube Turbo", model: .m68040, machine: .cubeTurbo, dimension: false),
        MachinePreset(name: "NeXTcube Turbo with NeXTdimension", model: .m68040, machine: .cubeTurbo, dimension: true),
        MachinePreset(name: "NeXTstation Color", model: .m68040, machine: .colorStation, dimension: false),
        MachinePreset(name: "NeXTstation Turbo Color", model: .m68040, machine: .colorStationTurbo, dimension: false),
    ]
}

/// The three things MacXT keeps in the user defaults: the ROM for each kind of board
/// ("ROMs"), the setup the window had last ("LastMachine") and the saved machines
/// ("Machines"). They are stored as property lists, so `defaults read` shows them.
struct MachineStore {
    let defaults: UserDefaults

    /// The application's own defaults. A build run without its bundle uses the same.
    static var standard: MachineStore {
        let domain = "com.agentiloop.MacXT"
        return MachineStore(defaults: Bundle.main.bundleIdentifier == domain ? .standard : UserDefaults(suiteName: domain) ?? .standard)
    }

    var roms: [ROMKind: URL] {
        get {
            let paths = defaults.dictionary(forKey: "ROMs") as? [String: String] ?? [:]
            return Dictionary(uniqueKeysWithValues: paths.compactMap { kind, path in
                ROMKind(rawValue: kind).map { ($0, URL(fileURLWithPath: path)) }
            })
        }
        nonmutating set {
            defaults.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.rawValue, $1.path) }), forKey: "ROMs")
        }
    }

    var last: SavedMachine? {
        get { Self.value(from: defaults.object(forKey: "LastMachine")) }
        nonmutating set { defaults.set(newValue.flatMap(Self.propertyList), forKey: "LastMachine") }
    }

    var machines: [SavedMachine] {
        get { Self.value(from: defaults.object(forKey: "Machines")) ?? [] }
        nonmutating set { defaults.set(Self.propertyList(newValue), forKey: "Machines") }
    }

    private static func propertyList<Value: Encodable>(_ value: Value) -> Any? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    // What is stored may be from another version or edited by hand: anything that does
    // not read back is taken as not there.
    private static func value<Value: Decodable>(from propertyList: Any?) -> Value? {
        guard let propertyList, JSONSerialization.isValidJSONObject(propertyList),
              let data = try? JSONSerialization.data(withJSONObject: propertyList) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
}

extension EmulatorSession {
    /// The saved machine the window has, while its processor, board and NeXTdimension
    /// board are still that machine's.
    var savedMachine: SavedMachine? {
        machines.first { $0.name == savedName && isSame($0.setup.model, $0.setup.machine, $0.setup.dimension != nil) }
    }

    private func isSame(_ model: CPUModel, _ machine: MachineType, _ dimension: Bool) -> Bool {
        self.model == model && self.machine == machine && (dimensionURL != nil) == dimension
    }

    func isSelected(_ preset: MachinePreset) -> Bool {
        savedMachine == nil && isSame(preset.model, preset.machine, preset.dimension)
    }

    /// The toolbar's name for the machine chosen.
    var machineName: String {
        if let savedMachine { return savedMachine.name }
        if let preset = MachinePreset.all.first(where: isSelected) { return preset.name }
        return "\(model.rawValue) \(machine.rawValue)" + (dimensionURL == nil ? "" : " with NeXTdimension")
    }

    /// Makes the window's machine a ready-made one. Without an EEPROM image chosen for
    /// it, the NeXTdimension board stays out until one is (`askForROMs`).
    func select(_ preset: MachinePreset) {
        savedName = nil
        model = preset.model
        machine = preset.machine
        dimensionURL = preset.dimension ? roms[.dimension] : nil
    }

    /// Makes the window's machine a saved one, with its disks and settings.
    func select(_ saved: SavedMachine) {
        setup = saved.setup
        savedName = saved.name
    }

    /// Saves the window's setup under `name`, in place of a machine of that name.
    func save(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let saved = SavedMachine(name: name, setup: setup)
        if let index = machines.firstIndex(where: { $0.name == name }) {
            machines[index] = saved
        } else {
            machines.append(saved)
        }
        savedName = name
    }

    /// Gives a saved machine another name, unless that is empty or taken.
    func rename(_ saved: SavedMachine, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !machines.contains(where: { $0.name == name }),
              let index = machines.firstIndex(of: saved) else { return }
        machines[index].name = name
        if savedName == saved.name { savedName = name }
    }

    func delete(_ saved: SavedMachine) {
        machines.removeAll { $0 == saved }
        if savedName == saved.name { savedName = nil }
    }

    /// Makes `url` the ROM of every machine with that kind of board, the one chosen included.
    func setROM(_ url: URL, for kind: ROMKind) {
        roms[kind] = url
        if kind == machine.romKind { romURL = url }
        if kind == .dimension, dimensionURL != nil { dimensionURL = url }
    }

    /// Puts the NeXTdimension board in or takes it out.
    func setBoard(_ installed: Bool) {
        dimensionURL = installed ? roms[.dimension] : nil
        if installed { askForROMs(dimension: true) }
    }

    // The rest asks the user.

    /// Asks for the ROM of the machine chosen if none was chosen for its kind of board
    /// yet, and with `dimension` the same for the NeXTdimension board, which is then put in.
    func askForROMs(dimension: Bool = false) {
        if romURL == nil { romURL = roms[machine.romKind] }
        if romURL == nil { chooseROM(for: machine.romKind) }
        if dimension, dimensionURL == nil, chooseROM(for: .dimension) { dimensionURL = roms[.dimension] }
    }

    @discardableResult
    func chooseROM(for kind: ROMKind) -> Bool {
        guard let url = choose(kind.prompt, in: "Downloads") else { return false }
        setROM(url, for: kind)
        return true
    }

    /// A ready-made machine from the menu: it asks for a ROM it has not got.
    func pick(_ preset: MachinePreset) {
        select(preset)
        askForROMs(dimension: preset.dimension)
    }

    /// Save Current as…: asks for the name.
    func saveCurrent() {
        let alert = NSAlert()
        alert.messageText = "Save this machine as"
        alert.informativeText = "The machine, its ROM and disks and the Machine menu's settings are saved under this name, and the Machine menu lists it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = savedMachine?.name ?? "My " + machineName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { save(named: field.stringValue) }
    }
}

/// The machines to pick from, the saved ones, the ROM files and the parts by hand: the
/// items of the toolbar's machine menu, and the first of the Machine menu.
struct MachineItems: View {
    @ObservedObject var session: EmulatorSession

    var body: some View {
        ForEach(MachinePreset.all) { preset in
            Toggle(preset.name, isOn: Binding(get: { session.isSelected(preset) }, set: { _ in session.pick(preset) }))
        }
        // A section is set off from the items around it.
        Section("My Machines") {
            ForEach(session.machines) { saved in
                Toggle(saved.name, isOn: Binding(get: { session.savedMachine == saved }, set: { _ in session.select(saved) }))
            }
            Button("Save Current as…") { session.saveCurrent() }
            Button("Manage Machines…") { session.managingMachines = true }.disabled(session.machines.isEmpty)
        }
        // Chosen once: every machine with that kind of board uses the file.
        Menu("ROM Files") {
            ForEach(ROMKind.allCases) { kind in
                Button("\(kind.title): \(session.name(of: session.roms[kind]) ?? "Choose…")") { session.chooseROM(for: kind) }
            }
        }
        Menu("Custom") {
            Text("CPU: 68040")
            Picker("Board", selection: $session.machine) {
                ForEach(MachineType.allCases) { machine in Text(machine.rawValue).tag(machine) }
            }
            Toggle("NeXTdimension Board", isOn: Binding(get: { session.dimensionURL != nil }, set: { session.setBoard($0) }))
        }
    }
}

/// Manage Machines…: the saved machines, to rename or delete.
struct MachineList: View {
    @ObservedObject var session: EmulatorSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("My Machines").font(.headline)
            if session.machines.isEmpty { Text("No machines are saved.").foregroundStyle(.secondary) }
            ForEach(session.machines) { saved in
                HStack {
                    MachineName(name: saved.name) { session.rename(saved, to: $0) }
                    Text(saved.setup.machine.rawValue + (saved.setup.dimension == nil ? "" : " with NeXTdimension"))
                        .foregroundStyle(.secondary)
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

private struct MachineName: View {
    @State var name: String
    let rename: (String) -> Void

    var body: some View {
        TextField("Name", text: $name).frame(width: 220).onSubmit { rename(name) }
    }
}
