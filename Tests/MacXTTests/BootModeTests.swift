import Foundation
import MC68HC68T1Clock
import PVBlock
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore
@testable import MacXTMachine

private func bootNVRAM(_ rtc: inout RTCSerial) throws -> [UInt8] {
    rtc.resetInterface()
    for _ in 0..<8 { _ = try rtc.exchange(false) }
    return try (0..<32).map { _ in
        var byte: UInt8 = 0
        for _ in 0..<8 { byte = (byte << 1) | (try rtc.exchange(false) ? 1 : 0) }
        return byte
    }
}

@Test(arguments: MachineType.allCases)
func bootModePreservesNVRAMAndChecksum(board: MachineType) throws {
    var rtc = RTCSerial(memoryCode: board.facts.memoryCode)
    let initial = try bootNVRAM(&rtc)
    #expect(rtc.verboseBoot)
    for verbose in [false, true, false] {
        rtc.verboseBoot = verbose
        rtc.reset()
        #expect(rtc.verboseBoot == verbose)
        let bytes = try bootNVRAM(&rtc)
        for index in 0..<30 where index != 14 { #expect(bytes[index] == initial[index]) }
        #expect(bytes[14] == (verbose ? 0x09 : 0x01))
        var sum = stride(from: 0, to: 32, by: 2).reduce(0) { $0 + Int(bytes[$1]) * 256 + Int(bytes[$1 + 1]) }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        #expect(sum == 0xFFFF)
    }
}

@Test @MainActor func bootModePersistsAndRestoresLegacyDefault() throws {
    let domain = "MacXTBootModeTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MachineStore(defaults: defaults)
    let session = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(session.verboseBoot)
    session.verboseBoot = false
    #expect(store.last?.setup.verboseBoot == false)
    let restored = EmulatorSession(store: store, arguments: ["MacXT"])
    #expect(!restored.verboseBoot)
    session.save(named: "Graphical")
    session.verboseBoot = true
    session.select(try #require(store.machines.first))
    #expect(!session.verboseBoot)
    let legacy = try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(MachineSetup()))
    #expect(legacy.verboseBoot == nil)
    session.setup = legacy
    #expect(session.verboseBoot)
}

@Test(arguments: MachineType.allCases)
func bootModeSurvivesMachineReset(board: MachineType) throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 0, 0x10, 0, 0, 0, 0, 0x20])
    let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board)
    for verbose in [false, true] {
        machine.bus.verboseBoot = verbose
        try machine.reset()
        #expect(machine.bus.verboseBoot == verbose)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_MODE_HD"] != nil), arguments: [false, true])
func bootModeRealBoot(verbose: Bool) throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_BOOT_MODE_HD"]))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-mode-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: source, to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    let rom = URL(fileURLWithPath: try #require(env["MACXT_BOOT_MODE_ROM"]))
    var target = try SCSITarget(writableDisk: disk)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let turbo = env["MACXT_BOOT_MODE_TURBO"] != nil
    let machine = try NeXTMachine(rom: Data(contentsOf: rom), model: .m68040,
                                  machine: MachineType(color: env["MACXT_BOOT_MODE_COLOR"] != nil, turbo: turbo),
                                  screen: env["MACXT_BOOT_MODE_WIDE"] == nil ? .standard : .init(width: 1920, height: 1080),
                                  scsiTargets: [0: target], floppyDrive: true)
    let ssd = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-boot-mode-ssd-\(UUID().uuidString).img")
    defer { try? FileManager.default.removeItem(at: ssd) }
    if let source = env["MACXT_BOOT_MODE_SSD"] {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: ssd)
        machine.bus.pvBlock = try PVBlockDevice(url: ssd)
    }
    let network = UserNetwork()
    machine.bus.network = network
    machine.bus.networkSpeed = 1000
    defer { network.stop() }
    machine.bus.verboseBoot = verbose
    let tracing = env["MACXT_BOOT_MODE_TRACE"] != nil
    let trace = BootTransitionTrace(machine: machine, verbose: verbose)
    var desktop = false
    var progressPanel = false
    var startupComplete = false
    let deadline = Date().addingTimeInterval(tracing ? 600 : 240)
    var lastText = ""
    while Date() < deadline && machine.instructions < 2_000_000_000 {
        if tracing && machine.instructions >= 200_000_000 {
            for _ in 0..<10_000_000 {
                trace.observe()
                try machine.run(instructions: 1)
            }
        } else {
            try machine.run(instructions: 10_000_000, skippingIdle: true)
        }
        let text = try guestScreenText(machine).joined(separator: " | ")
        if !verbose && text.contains("OPENSTEP") {
            progressPanel = progressPanel || text.contains("Checking disk")
            startupComplete = startupComplete || text.contains("Startup complete")
        }
        if text != lastText {
            print("BOOT MODE \(verbose ? "verbose" : "graphical") \(machine.instructions): \(text)")
            if !verbose, let folder = env["MACXT_BOOT_MODE_SCREENSHOTS"] {
                _ = try guestScreenText(machine, savingTo: URL(fileURLWithPath: folder)
                    .appendingPathComponent("graphical-\(machine.instructions).png").path)
            }
            lastText = text
        }
        if machine.instructions % 100_000_000 == 0 {
            print("BOOT STATE \(verbose) \(machine.instructions) PC \(String(machine.cpu.programCounter, radix: 16)) PV read \(machine.bus.pvBlock?.readBytes ?? 0) write \(machine.bus.pvBlock?.writeBytes ?? 0)")
        }
        if text.contains("File Viewer") { desktop = true; break }
    }
    if let folder = env["MACXT_BOOT_MODE_SCREENSHOTS"] {
        _ = try guestScreenText(machine, savingTo: URL(fileURLWithPath: folder)
            .appendingPathComponent("boot-\(verbose ? "verbose" : "graphical").png").path)
    }
    if !verbose && env["MACXT_BOOT_MODE_REQUIRE_PANEL"] != nil {
        #expect(progressPanel, "The guest did not display its OPENSTEP progress panel")
        #expect(startupComplete, "The guest progress panel did not reach Startup complete")
    }
    #expect(desktop, "The selected boot mode did not reach File Viewer")
    #expect(!trace.panicked, "The kernel panicked during the transition trace")
}

/// Read-only probes for the OPENSTEP 4.2 kernel extracted from the test bootstrap.
/// Addresses and argument locations were obtained from that kernel's symbols/disassembly.
private final class BootTransitionTrace {
    let machine: NeXTMachine
    let mode: String
    var panicked = false
    private var faults: [String: Int] = [:]
    private var parserSamples = 0
    private var pageZeroEvents = 0

    init(machine: NeXTMachine, verbose: Bool) {
        self.machine = machine
        mode = verbose ? "verbose" : "graphical"
    }

    private func physical(_ address: UInt32, bytes: Int = 4) -> UInt32? {
        let offset = Int(address &- NeXTBus.ramBase)
        guard offset <= machine.bus.ram.count - bytes else { return nil }
        return (0..<bytes).reduce(UInt32(0)) { $0 << 8 | UInt32(machine.bus.ram[offset + $1]) }
    }

    private func mapped(_ address: UInt32, user: Bool) -> UInt32? {
        let cpu = machine.cpu.m68040
        guard cpu.translationControlRegister & 0x8000 != 0 else { return address }
        for ttr in [cpu.dataTransparentTranslationRegister0, cpu.dataTransparentTranslationRegister1] {
            let mask = ~(ttr << 8) & 0xFF00_0000
            if ttr & 0x8000 != 0, (address ^ ttr) & mask == 0,
               ttr & 0x4000 != 0 || (ttr & 0x2000 != 0) == !user { return address }
        }
        let big = cpu.translationControlRegister & 0x4000 != 0
        let root = user ? cpu.userRootPointer : cpu.supervisorRootPointer
        guard let r = physical(root + (address >> 25) * 4), r & 2 != 0,
              let t = physical((r & 0xFFFF_FE00) + (address >> 18 & 0x7F) * 4), t & 2 != 0,
              var p = physical((t & (big ? 0xFFFF_FF80 : 0xFFFF_FF00)) +
                               (big ? address >> 13 & 31 : address >> 12 & 63) * 4) else { return nil }
        if p & 3 == 2 { p = physical(p & ~3) ?? 0 }
        guard p & 1 != 0 else { return nil }
        let mask: UInt32 = big ? 0x1FFF : 0xFFF
        return p & ~mask | address & mask
    }

    private func read(_ address: UInt32, bytes: Int = 4, user: Bool = false) -> UInt32? {
        var value: UInt32 = 0
        for offset in 0..<bytes {
            guard let at = mapped(address &+ UInt32(offset), user: user),
                  let byte = physical(at, bytes: 1) else { return nil }
            value = value << 8 | byte
        }
        return value
    }

    private func string(_ address: UInt32, user: Bool = false) -> String {
        var bytes: [UInt8] = []
        for offset in 0..<256 {
            guard let byte = read(address &+ UInt32(offset), bytes: 1, user: user) else { return "<unmapped>" }
            if byte == 0 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(UInt8(byte))
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func hex(_ value: UInt32?) -> String { value.map { String($0, radix: 16) } ?? "unmapped" }
    private func log(_ text: String) { print("TRANSITION \(mode) \(machine.instructions): \(text)") }

    func observe() {
        let pc = machine.cpu.programCounter
        switch pc {
        case 0x0400_491C, 0x0407_006A, 0x0406_7960, 0x0406_8710,
             0x0406_7B36, 0x0408_9B88, 0x0408_9BB6, 0x0408_9BF0,
             0x0400_BC66, 0x0400_1F96,
             0x0508_6BD2, 0x0508_6A9E, 0x0508_6AF0: break
        case 0x0405_C43C, 0x0400_901A, 0x0404_763E, 0x0409_47BE, 0x0409_48DE, 0x0400_54CA,
             0x0409_A574, 0x0400_1522, 0x0409_9E1C, 0x0400_14BE, 0x0409_9C96, 0x0409_97E4:
            guard pageZeroEvents > 0, pageZeroEvents < 200 else { return }
            pageZeroEvents += 1
            let sp = machine.cpu.m68040[address: 7]
            if pc == 0x0409_9C96 || pc == 0x0409_97E4 {
                log("vm_fault returned \(hex(machine.cpu.m68040[data: 0]))")
                return
            }
            log("kernel \(hex(pc)) caller=\(hex(read(sp))) args=\((1...4).map { hex(read(sp &+ UInt32($0 * 4))) }.joined(separator: ","))")
            return
        default: return
        }
        guard physical(0x0400_48FC) == 0x4E56_FF14 else { return }
        let cpu = machine.cpu.m68040
        let sp = cpu[address: 7]
        switch pc {
        case 0x0508_6BD2:
            if parserSamples < 32 {
                log("string table file=\(string(read(sp &+ 12, user: true) ?? 0, user: true))")
            }
        case 0x0508_6A9E, 0x0508_6AF0:
            guard parserSamples < 32 else { return }
            parserSamples += 1
            let fp = cpu[address: 6]
            let stream = cpu[address: 2]
            let cursor = read(stream &+ 8, user: true) ?? 0
            log("string table pc=\(hex(pc)) token=\(hex(cpu[data: 2])) key=\(string(read(fp &- 4, user: true) ?? 0, user: true)) destination=\(hex(read(fp &- 8, user: true))) cursor=\(hex(cursor)) remaining=\(hex(read(stream &+ 16, user: true))) input=\(string(cursor, user: true).debugDescription)")
        case 0x0400_491C:
            let args = cpu[address: 5]
            let argv = read(args &+ 4) ?? 0
            var arguments: [String] = []
            for index in 0..<12 {
                guard let address = read(argv &+ UInt32(index * 4), user: true), address != 0 else { break }
                arguments.append(string(address, user: true))
            }
            log("execve \(string(read(args) ?? 0, user: true)) argv=\(arguments)")
        case 0x0407_006A:
            log("kmioctl command=\(hex(cpu[address: 2])) data=\(hex(read(cpu[address: 3])))")
        case 0x0400_BC66:
            panicked = true
            log("PANIC \(string(read(sp &+ 4) ?? 0))")
        case 0x0400_1F96:
            let savedPC = read(sp &+ 2)
            let address = read(sp &+ 20)
            let ssw = read(sp &+ 12, bytes: 2)
            let key = "pc=\(hex(savedPC)) address=\(hex(address)) ssw=\(hex(ssw))"
            faults[key, default: 0] += 1
            let count = faults[key]!
            if count <= 3 || count % 10_000 == 0 {
                log("buserr \(key) count=\(count) frame=\(hex(read(sp &+ 6, bytes: 2))) urp=\(hex(cpu.userRootPointer))")
                if savedPC == 0x0500_66C0 || savedPC == 0x0500_66C2, address == 0, count <= 3 {
                    if pageZeroEvents == 0 { pageZeroEvents = 1 }
                    let urp = cpu.userRootPointer
                    let r = physical(urp)
                    let t = r.flatMap { $0 & 2 != 0 ? physical($0 & 0xFFFF_FE00) : nil }
                    let big = cpu.translationControlRegister & 0x4000 != 0
                    let p = t.flatMap { $0 & 2 != 0 ? physical($0 & (big ? 0xFFFF_FF80 : 0xFFFF_FF00)) : nil }
                    log("page0 tc=\(hex(cpu.translationControlRegister)) root=\(hex(r)) table=\(hex(t)) page=\(hex(p)) mapped=\(hex(mapped(0, user: true))) sr=\(hex(UInt32(cpu.statusRegister))) handlerPC=\(hex(read(sp &+ 2))) dtt0=\(hex(cpu.dataTransparentTranslationRegister0)) dtt1=\(hex(cpu.dataTransparentTranslationRegister1))")
                }
                if savedPC == 0x0500_66C0 || savedPC == 0x0500_66C2, count == 1 {
                    log("strcpy a0=\(hex(cpu[address: 0])) a1=\(hex(cpu[address: 1])) usp=\(hex(cpu.userStackPointer)) stack=\((0..<8).map { hex(read(cpu.userStackPointer &+ UInt32($0 * 4), user: true)) }.joined(separator: ","))")
                }
            }
        default:
            log("display entry pc=\(hex(pc)) caller=\(hex(read(sp)))")
        }
    }
}
