import I860
import Intel82077
import MB8795Ethernet
import NeXTdimension
import Foundation
import Testing
@testable import MacXT

/// User defaults of their own for one test, and a folder for its files; both are removed
/// when `body` returns.
@MainActor private func withStore(_ body: (MachineStore, URL) throws -> Void) throws {
    let domain = "MacXTTests-\(UUID().uuidString)"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: folder)
    }
    try body(MachineStore(defaults: defaults), folder)
}

private func file(_ name: String, in folder: URL, bytes: Int = 16) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data(count: bytes).write(to: url)
    return url
}

// A window opened from the Finder has no options.
private let noOptions = ["MacXT"]

@MainActor @Test func setupIsRememberedAndTheNextLaunchWaitsForStart() throws {
    try withStore { store, folder in
        let first = EmulatorSession(store: store, arguments: noOptions)
        #expect(first.setup == MachineSetup() && first.remembers)
        first.machine = .colorStationTurbo
        first.romURL = try file("turbo.rom", in: folder)
        first.hardDiskURL = try file("hd.img", in: folder)
        first.insert(try file("user.iso", in: folder, bytes: 4096), in: .cdROM)
        first.insert(try file("floppy.img", in: folder, bytes: Floppy.sizes[1]), in: .floppy, locked: true)
        first.screenSizeChoice = .hd
        first.limitsSpeed = true
        first.cdDrive = false
        first.networkOn = false
        first.soundOn = false
        first.atcSoundFix = false
        first.networkSpeed = 1000
        first.superCharger = .double
        first.i860Model = .xp
        first.screen = .main
        #expect(first.notice == nil)

        let second = EmulatorSession(store: store, arguments: noOptions)
        #expect(second.setup == first.setup)
        #expect(second.machine == .colorStationTurbo && second.romURL == first.romURL && second.screenSizeChoice == .hd)
        #expect(second.url(in: .cdROM)?.lastPathComponent == "user.iso" && second.floppyLocked)
        #expect(second.limitsSpeed && !second.cdDrive && !second.networkOn && !second.soundOn && second.screen == .main)
        #expect(!second.atcSoundFix && second.networkSpeed == 1000 && second.superCharger == .double && second.i860Model == .xp)
        // The hard disk is written in place: nothing runs before Start.
        #expect(!second.hasMachine && !second.running)

        // What is taken out is forgotten too.
        second.insert(nil, in: .floppy)
        second.dimensionURL = try file("board.rom", in: folder)
        let third = EmulatorSession(store: store, arguments: noOptions)
        #expect(third.url(in: .floppy) == nil && !third.floppyLocked && third.dimensionURL == second.dimensionURL)
    }
}

@MainActor @Test func eachKindOfBoardKeepsItsROM() throws {
    try withStore { store, folder in
        let standard = try file("v66.rom", in: folder), turbo = try file("v74.rom", in: folder)
        let session = EmulatorSession(store: store, arguments: noOptions)
        session.romURL = standard
        // A turbo board has another ROM, and none was chosen for it yet.
        session.machine = .cubeTurbo
        #expect(session.romURL == nil)
        session.romURL = turbo
        session.machine = .colorStation
        #expect(session.romURL == standard)
        session.machine = .cube
        #expect(session.romURL == standard)
        session.machine = .colorStationTurbo
        #expect(session.romURL == turbo)
        #expect(store.roms == [.standard: standard, .turbo: turbo])

        // A file chosen for another kind of board leaves this machine's ROM alone.
        let newer = try file("v66-b.rom", in: folder), board = try file("board.rom", in: folder)
        session.setROM(newer, for: .standard)
        session.setROM(board, for: .dimension)
        #expect(session.romURL == turbo && session.dimensionURL == nil)
        session.setROM(newer, for: .turbo)
        #expect(session.romURL == newer)
        #expect(EmulatorSession(store: store, arguments: noOptions).roms == [.standard: newer, .turbo: newer, .dimension: board])
    }
}

@MainActor @Test func readyMadeMachinesSetTheProcessorTheBoardAndTheROM() throws {
    #expect(MachinePreset.all.map(\.name) == ["NeXTcube", "NeXTcube with NeXTdimension", "NeXTcube Turbo",
                                               "NeXTcube Turbo with NeXTdimension", "NeXTstation Color",
                                               "NeXTstation Turbo Color"])
    try withStore { store, folder in
        let standard = try file("v66.rom", in: folder), turbo = try file("v74.rom", in: folder)
        let board = try file("board.rom", in: folder), disk = try file("hd.img", in: folder)
        let session = EmulatorSession(store: store, arguments: noOptions)
        #expect(session.machineName == "NeXTcube" && session.isSelected(MachinePreset.all[0]))
        // Without an EEPROM image the board stays out, and the machine is the plain cube.
        session.select(MachinePreset.all[1])
        #expect(session.dimensionURL == nil && session.machineName == "NeXTcube")

        session.setROM(standard, for: .standard)
        session.setROM(turbo, for: .turbo)
        session.setROM(board, for: .dimension)
        session.hardDiskURL = disk
        session.screenSizeChoice = .hd
        session.model = .m68030
        #expect(session.machineName == "68030 NeXTcube" && !MachinePreset.all.contains(where: session.isSelected))
        // Another screen than NeXT's needs a 68040; the choice is kept for one.
        #expect(session.screenSizeAtStart == .standard && session.takes(.standard) && !session.takes(.hd))
        for preset in MachinePreset.all {
            session.select(preset)
            #expect(session.isSelected(preset) && session.machineName == preset.name)
            #expect(MachinePreset.all.filter(session.isSelected) == [preset])
            #expect(session.model == .m68040 && session.machine == preset.machine)
            #expect(session.romURL == (preset.machine.isTurbo ? turbo : standard))
            #expect(session.dimensionURL == (preset.dimension ? board : nil))
            // Disks and the screen size are not the machine's to change.
            #expect(session.hardDiskURL == disk && session.screenSizeChoice == .hd)
            // Every one of them can have the bigger screen.
            #expect(session.screenSizeAtStart == .hd && session.takes(.standard) && session.takes(.hd))
        }
    }
}

@MainActor @Test func machinesAreSavedByNameWithTheirDisksAndSettings() throws {
    try withStore { store, folder in
        let session = EmulatorSession(store: store, arguments: noOptions)
        session.setROM(try file("v66.rom", in: folder), for: .standard)
        session.setROM(try file("v74.rom", in: folder), for: .turbo)
        session.setROM(try file("board.rom", in: folder), for: .dimension)
        session.select(MachinePreset.all[1])
        session.hardDiskURL = try file("color.img", in: folder)
        session.insert(try file("developer.iso", in: folder, bytes: 4096), in: .cdROM)
        session.networkOn = false
        session.save(named: "  NeXTSTEP 3.3 color ")
        session.save(named: "  ")
        let color = session.setup
        #expect(session.machines == [SavedMachine(name: "NeXTSTEP 3.3 color", setup: color)])
        #expect(session.machineName == "NeXTSTEP 3.3 color" && !MachinePreset.all.contains(where: session.isSelected))

        session.select(MachinePreset.all[5])
        session.hardDiskURL = try file("wide.img", in: folder)
        session.insert(nil, in: .cdROM)
        session.networkOn = true
        session.screenSizeChoice = .hd
        session.save(named: "Wide")
        #expect(session.machines.map(\.name) == ["NeXTSTEP 3.3 color", "Wide"] && session.machineName == "Wide")
        // The disk in a drive may change: the machine is still that one. Its board may not.
        session.insert(try file("other.iso", in: folder, bytes: 4096), in: .cdROM)
        #expect(session.machineName == "Wide")
        session.machine = .cubeTurbo
        #expect(session.machineName == "NeXTcube Turbo")

        session.select(session.machines[0])
        #expect(session.setup == color && session.machineName == "NeXTSTEP 3.3 color" && session.savedMachine == session.machines[0])
        // Saved again under its name, a machine takes the place of the one saved before.
        session.limitsSpeed = true
        session.save(named: "NeXTSTEP 3.3 color")
        #expect(session.machines.count == 2 && session.machines[0].setup.realSpeed)

        // The next launch has the list and the machine that was chosen.
        let next = EmulatorSession(store: store, arguments: noOptions)
        #expect(next.machines == session.machines && next.machineName == "NeXTSTEP 3.3 color" && next.setup == session.setup)
        next.rename(next.machines[0], to: "Wide")
        next.rename(next.machines[0], to: " ")
        #expect(next.machines.map(\.name) == ["NeXTSTEP 3.3 color", "Wide"])
        next.rename(next.machines[0], to: "ColorMachine")
        #expect(next.machines.map(\.name) == ["ColorMachine", "Wide"] && next.machineName == "ColorMachine")
        next.delete(next.machines[0])
        #expect(next.machines.map(\.name) == ["Wide"] && next.machineName == "NeXTcube with NeXTdimension")
        #expect(store.machines == next.machines && store.last?.name == "")
    }
}
@MainActor @Test(arguments: MachineSpeed.allCases, [false, true])
func namedMachinesRestoreEveryDriveAndMachineSetting(speed: MachineSpeed, enabled: Bool) throws {
    try withStore { store, folder in
        let session = EmulatorSession(store: store, arguments: noOptions)
        let rom = try file("machine.rom", in: folder)
        let board = try file("dimension.rom", in: folder)
        let disk = try file("hard disk.img", in: folder)
        let cd = try file("disc.iso", in: folder, bytes: 4096)
        let floppy = try file("tools.img", in: folder, bytes: Floppy.sizes[2])
        // Set through the same properties and insertion methods as the menus, not setup.
        session.model = .m68030
        session.machine = .cubeTurbo
        session.romURL = rom
        session.dimensionURL = board
        session.hardDiskURL = disk
        session.insert(cd, in: .cdROM)
        session.insert(floppy, in: .floppy, locked: enabled)
        session.screenSizeChoice = .hd
        session.limitsSpeed = enabled
        session.cdDrive = enabled
        session.networkOn = enabled
        session.soundOn = enabled
        session.atcSoundFix = enabled
        session.networkSpeed = 2500
        session.superCharger = speed
        session.i860Model = enabled ? .xp : .xr
        session.screen = .dimension
        let expected = MachineSetup(model: .m68030, machine: .cubeTurbo, rom: rom.path,
                                    dimension: board.path, screen: .hd, hardDisk: disk.path,
                                    cd: cd.path, floppy: floppy.path, floppyLocked: enabled,
                                    realSpeed: enabled, cdDrive: enabled, network: enabled,
                                    sound: enabled, display: .dimension,
                                    atcSoundFix: enabled ? nil : false, networkSpeed: 2500,
                                    superCharger: speed == .normal ? nil : speed.rawValue,
                                    i860XP: enabled ? true : nil)
        session.save(named: "All settings")
        #expect(store.machines == [SavedMachine(name: "All settings", setup: expected)])
        // Leave a different configuration selected, with all drives empty.
        session.setup = MachineSetup()
        session.save(named: "Empty")
        let reopened = EmulatorSession(store: store, arguments: noOptions)
        #expect(reopened.setup == MachineSetup() && reopened.savedName == "Empty")
        let saved = try #require(reopened.machines.first { $0.name == "All settings" })
        reopened.select(saved)
        #expect(reopened.model == .m68030 && reopened.machine == .cubeTurbo)
        #expect(reopened.romURL == rom && reopened.dimensionURL == board)
        #expect(reopened.hardDiskURL == disk && reopened.cdURL == cd && reopened.floppyURL == floppy)
        #expect(reopened.floppyLocked == enabled && reopened.cdDrive == enabled)
        #expect(reopened.screenSizeChoice == .hd && reopened.screen == .dimension)
        #expect(reopened.limitsSpeed == enabled && reopened.networkOn == enabled)
        #expect(reopened.soundOn == enabled && reopened.atcSoundFix == enabled)
        #expect(reopened.networkSpeed == 2500 && reopened.superCharger == speed)
        #expect(reopened.i860Model == (enabled ? .xp : .xr))
        #expect(reopened.setup == expected && store.last == saved)
        #expect(!reopened.hasMachine && !reopened.running)
        let nextLaunch = EmulatorSession(store: store, arguments: noOptions)
        #expect(nextLaunch.setup == expected && nextLaunch.savedName == saved.name)
        // Restoring an empty setup must clear old media, write protection and acceleration.
        reopened.select(try #require(reopened.machines.first { $0.name == "Empty" }))
        #expect(reopened.hardDiskURL == nil && reopened.cdURL == nil && reopened.floppyURL == nil)
        #expect(!reopened.floppyLocked && reopened.dimensionURL == nil && reopened.romURL == nil)
        #expect(reopened.superCharger == .normal && reopened.i860Model == .xr && reopened.setup == MachineSetup())
        // Saving under the same name replaces the entire snapshot, including empty drives.
        reopened.save(named: saved.name)
        #expect(store.machines.count == 2)
        #expect(store.machines.first { $0.name == saved.name }?.setup == MachineSetup())
    }
}

@MainActor @Test func namedMachinesKeepEveryOfferedMachineChoice() throws {
    try withStore { store, _ in
        let session = EmulatorSession(store: store, arguments: noOptions)
        var expected: [SavedMachine] = []
        for model in CPUModel.allCases {
            for machine in MachineType.allCases {
                for screen in ScreenSize.all {
                    for display in EmulatorSession.Screen.allCases {
                        for speed in Ethernet.speeds {
                            session.model = model
                            session.machine = machine
                            session.screenSizeChoice = screen
                            session.screen = display
                            session.networkSpeed = speed
                            let setup = MachineSetup(model: model, machine: machine, screen: screen,
                                                     display: display, networkSpeed: speed == 10 ? nil : speed)
                            let name = "Choice \(expected.count)"
                            session.save(named: name)
                            expected.append(SavedMachine(name: name, setup: setup))
                        }
                    }
                }
            }
        }
        let reopened = EmulatorSession(store: store, arguments: noOptions)
        #expect(reopened.machines == expected)
        for saved in reopened.machines {
            reopened.select(saved)
            #expect(reopened.setup == saved.setup)
        }
    }
}



@MainActor @Test func optionsOnTheCommandLineLeaveWhatIsRememberedAlone() throws {
    try withStore { store, folder in
        let turbo = try file("v74.rom", in: folder), disk = try file("hd.img", in: folder)
        let window = EmulatorSession(store: store, arguments: noOptions)
        window.machine = .colorStationTurbo
        window.romURL = turbo
        window.soundOn = false
        window.save(named: "Mine")
        let remembered = try #require(store.last)

        // No --rom, so that it does not start.
        let scripted = EmulatorSession(store: store, arguments: ["MacXT", "--hd", disk.path, "--no-network"])
        #expect(!scripted.remembers)
        #expect(scripted.machine == .cube && scripted.romURL == nil && scripted.soundOn && !scripted.networkOn)
        #expect(scripted.atcSoundFix)
        #expect(!EmulatorSession(store: store, arguments: ["MacXT", "--no-atc-fix"]).atcSoundFix)
        #expect(scripted.networkSpeed == 10)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--network-speed", "2500"]).networkSpeed == 2500)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--network-speed", "55"]).networkSpeed == 10)
        #expect(scripted.superCharger == .normal)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-charger", "2"]).superCharger == .double)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-charger", "4"]).superCharger == .quadruple)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-charger", "3"]).superCharger == .normal)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-turbo", "2"]).superCharger == .double)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-turbo", "4"]).superCharger == .quadruple)
        #expect(EmulatorSession(store: store, arguments: ["MacXT", "--super-turbo", "3"]).superCharger == .normal)
        #expect(scripted.hardDiskURL?.path == disk.path && scripted.savedName == nil)
        // The ROM files and the saved machines are there to pick from all the same.
        #expect(scripted.roms == [.turbo: turbo] && scripted.machines.map(\.name) == ["Mine"])
        scripted.machine = .cubeTurbo
        #expect(scripted.romURL == turbo)
        scripted.romURL = disk
        scripted.select(scripted.machines[0])
        scripted.limitsSpeed = true
        #expect(store.last == remembered && store.roms == [.turbo: turbo])

        // The ROM named on the command line is the machine's, whatever kind of board it has
        // and whatever ROM is remembered for that. (This file is no ROM: nothing starts.)
        let named = EmulatorSession(store: store, arguments: ["MacXT", "--rom", disk.path, "--turbo", "--color"])
        #expect(named.machine == .colorStationTurbo && named.romURL?.path == disk.path && !named.hasMachine)
        let plain = EmulatorSession(store: store, arguments: ["MacXT", "--rom", disk.path])
        #expect(plain.machine == .cube && plain.romURL?.path == disk.path)
        #expect(store.roms == [.turbo: turbo])
    }
}

@MainActor @Test(arguments: MachineSpeed.allCases, MachineSpeed.allCases)
func superChargerCommandLineNameTakesPrecedence(speed: MachineSpeed, legacy: MachineSpeed) throws {
    try withStore { store, _ in
        store.last = SavedMachine(name: "Remembered", setup: MachineSetup(superCharger: 4))
        let remembered = store.last
        let currentOption = ["--super-charger", String(speed.rawValue)]
        let legacyOption = ["--super-turbo", String(legacy.rawValue)]
        for options in [currentOption + legacyOption, legacyOption + currentOption] {
            let session = EmulatorSession(store: store, arguments: ["MacXT"] + options)
            #expect(session.superCharger == speed)
            #expect(!session.remembers && !session.hasMachine)
            #expect(store.last == remembered)
        }
    }
}

@MainActor @Test func aFileThatIsGoneIsNamedInsteadOfStarted() throws {
    try withStore { store, folder in
        let rom = try file("v66.rom", in: folder), disk = try file("hd.img", in: folder)
        let session = EmulatorSession(store: store, arguments: noOptions)
        session.romURL = rom
        session.hardDiskURL = disk
        #expect(session.name(of: disk) == "hd.img" && session.name(of: nil) == nil)
        try FileManager.default.removeItem(at: disk)
        #expect(session.name(of: disk) == "hd.img (missing)")
        session.start()
        #expect(!session.hasMachine && session.notice == "Could not start: \(disk.path) is missing")
    }
}

@MainActor @Test func whatDoesNotReadBackFromTheDefaultsIsTakenAsNotThere() throws {
    try withStore { store, _ in
        #expect(store.last == nil && store.machines.isEmpty && store.roms.isEmpty)
        store.defaults.set(["name": "x", "setup": ["machine": "NeXTstation Mono"]], forKey: "LastMachine")
        store.defaults.set("none", forKey: "Machines")
        store.defaults.set(["standard": "/a", "other": "/b", "turbo": 3], forKey: "ROMs")
        #expect(store.last == nil && store.machines.isEmpty && store.roms.isEmpty)
        let session = EmulatorSession(store: store, arguments: noOptions)
        #expect(session.setup == MachineSetup() && session.machines.isEmpty)
        // A screen size that is no longer offered becomes the boards' own.
        var odd = MachineSetup(machine: .cubeTurbo)
        odd.screen = ScreenSize(width: 1600, height: 1200)
        store.last = SavedMachine(name: "", setup: odd)
        #expect(store.defaults.dictionary(forKey: "LastMachine") != nil)
        let next = EmulatorSession(store: store, arguments: noOptions)
        #expect(next.machine == .cubeTurbo && next.screenSizeChoice == .standard)
        // A setup saved before Machine > ATC Sound Fix existed reads back, with it on.
        var older = try #require(store.defaults.dictionary(forKey: "LastMachine"))
        var setup = try #require(older["setup"] as? [String: Any])
        setup["atcSoundFix"] = nil
        older["setup"] = setup
        store.defaults.set(older, forKey: "LastMachine")
        #expect(store.last?.setup.machine == .cubeTurbo)
        #expect(EmulatorSession(store: store, arguments: noOptions).atcSoundFix)
        #expect(EmulatorSession(store: store, arguments: noOptions).networkSpeed == 10)
        // So does one saved before Machine > Super Charger, with it off; and a speed that is
        // not offered is off.
        #expect(setup["superTurbo"] == nil && EmulatorSession(store: store, arguments: noOptions).superCharger == .normal)
        setup["superTurbo"] = 3
        older["setup"] = setup
        store.defaults.set(older, forKey: "LastMachine")
        #expect(store.last?.setup.superCharger == 3)
        #expect(EmulatorSession(store: store, arguments: noOptions).superCharger == .normal)
        setup["superTurbo"] = 4
        older["setup"] = setup
        store.defaults.set(older, forKey: "LastMachine")
        #expect(EmulatorSession(store: store, arguments: noOptions).superCharger == .quadruple)
    }
}

@MainActor @Test(arguments: MachineSpeed.allCases, MachineSpeed.allCases)
func superChargerIsTheSpeedOfTheNextMachineStarted(speed: MachineSpeed, next: MachineSpeed) throws {
    try withStore { store, folder in
        // A ROM whose program is BRA.S to itself.
        var rom = Data(repeating: 0, count: 64 * 1024)
        rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
        rom.replaceSubrange(0x100..<0x102, with: [0x60, 0xFE])
        let url = folder.appendingPathComponent("loop.rom")
        try rom.write(to: url)
        let session = EmulatorSession(store: store, arguments: noOptions)
        session.romURL = url
        session.cdDrive = false
        session.networkOn = false
        session.soundOn = false
        session.superCharger = speed
        #expect(session.setup.superCharger == (speed == .normal ? nil : speed.rawValue))
        session.start()
        #expect(session.hasMachine && session.notice == nil && session.machineSuperCharger == speed)
        // Selection and Reset leave the current machine's speed alone, including when
        // switching back to Off. The saved selection belongs to the next Start.
        session.superCharger = next
        let savedSpeed = next == .normal ? nil : next.rawValue
        #expect(session.machineSuperCharger == speed && store.last?.setup.superCharger == savedSpeed)
        session.reset()
        #expect(session.hasMachine && session.machineSuperCharger == speed)
        #expect(session.superCharger == next && store.last?.setup.superCharger == savedSpeed)
        let restored = EmulatorSession(store: store, arguments: noOptions)
        #expect(!restored.hasMachine && restored.superCharger == next)
        session.start()
        #expect(session.hasMachine && session.notice == nil && session.machineSuperCharger == next)
    }
}

@Test(arguments: [nil, 2, 4] as [Int?])
func superChargerKeepsTheStoredKey(speed: Int?) throws {
    let setup = MachineSetup(superCharger: speed)
    let data = try JSONEncoder().encode(setup)
    let stored = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(stored["superTurbo"] as? Int == speed)
    #expect(stored["superCharger"] == nil)
    #expect(try JSONDecoder().decode(MachineSetup.self, from: data) == setup)
}
