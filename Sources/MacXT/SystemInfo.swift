import UserModeNetwork
import AppKit

/// A snapshot of the running machine, not the settings for its next start.
struct SystemInfoReport: Sendable {
    static let port: UInt16 = 3334
    static let clipboardPort: UInt16 = 3335
    let text: String

    init(machine: NeXTMachine) {
        let bus = machine.bus
        let fpu: String
        switch machine.model {
        case .m68000, .m68020: fpu = "None configured"
        case .m68030: fpu = "Motorola 68882 (emulated)"
        case .m68040: fpu = "68040 integrated FPU (emulated)"
        }
        var lines = [
            "MacXT System Info",
            "by Todd Bruss",
            "CPU: Motorola \(machine.model.rawValue)",
            "Board: \(MachineType(color: bus.color, turbo: bus.turbo).rawValue)",
            "Super Charger: \(bus.speed.rawValue)x (running machine)",
            "CPU timing: \(bus.cpuFrequencyMHz) MHz equivalent",
            "Timing model: 4 clocks/instruction; not measured CPU MHz",
            "Instruction budget: \(Double(bus.instructionsPerSecond) / 1_000_000) million/device second",
            "RAM: \(bus.ram.count / (1024 * 1024)) MiB installed",
            "RAM speed: \(bus.speed.rawValue)x CPU transfer budget (not physical MHz)",
            "FPU: \(fpu)",
            "FPU speed: no independent clock model",
            "Video RAM (CPU board): \(bus.video.count / 1024) KiB",
            "Screen (CPU board): \(bus.screen.width) x \(bus.screen.height)",
            "Screen colors (CPU board): \(bus.color ? "4,096 colors (12-bit)" : "4 grayscale shades (2-bit)")",
            "Video RAM speed: \(bus.speed.rawValue)x CPU transfer budget",
            "Network speed: \(bus.networkSpeed) Mb/s (configured link)",
            "Bus speed: \(bus.speed.rawValue)x CPU/NextBus transfer budget; device clocks fixed",
            "Device timing: 1 microsecond ticks (unchanged by Super Charger)"
        ]
        if let board = bus.dimension?.board {
            lines += ["NeXTdimension: Intel i860; \(bus.speed.rawValue)x CPU/RAM/VRAM work budget",
                      "NeXTdimension video RAM: \(board.vramBytes / 1024) KiB",
                      "NeXTdimension screen: \(board.screen.width) x \(board.screen.height)",
                      "NeXTdimension colors: 16,777,216 colors (24-bit)"]
        }
        lines.append("Disk speed: SCSI DMA at its own rate, unchanged by Super Charger")
        text = lines.joined(separator: "\n") + "\n"
    }
}

/// One bounded, read-only UTF-8 report per connection to the private gateway.
final class SystemInfoService: GuestService {
    private let report: SystemInfoReport
    init(report: SystemInfoReport) { self.report = report }
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        send(Data(report.text.utf8))
        close()
    }
    func received(_ data: Data) {}
    func drained() {}
    func closed() {}
}

/// A fixed 68040 workload in isolated machines, never the user's running guest.
enum SystemInfoBenchmark {
    static let instructions = 2_000_000

    struct Sample {
        let speed: Int
        let guestSeconds: Double
        let hostSeconds: Double
    }

    static func run() throws -> [Sample] {
        var rom = Data(repeating: 0, count: 128 * 1024)
        rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
        // ADDQ.L #1,$04000200; BRA.S back. Every pair changes RAM.
        rom.replaceSubrange(0x100..<0x108, with: [0x52, 0xB9, 4, 0, 2, 0, 0x60, 0xF8])
        var samples: [Sample] = []
        for speed in MachineSpeed.allCases {
            var guests: [Double] = [], hosts: [Double] = []
            for _ in 0..<3 {
                let machine = try NeXTMachine(rom: rom, model: .m68040, speed: speed)
                try machine.run(instructions: 20_000, skippingIdle: true)
                let counter = try machine.bus.readLong(at: 0x0400_0200)
                let before = try machine.bus.readLong(at: 0x0201_A000)
                let started = ProcessInfo.processInfo.systemUptime
                try machine.run(instructions: instructions, skippingIdle: true)
                let host = ProcessInfo.processInfo.systemUptime - started
                let after = try machine.bus.readLong(at: 0x0201_A000)
                guard machine.instructions == instructions + 20_000,
                      machine.idleInstructions == 0,
                      try machine.bus.readLong(at: 0x0400_0200) == counter + UInt32(instructions / 2),
                      after > before, host > 0 else {
                    throw NSError(domain: "SystemInfoBenchmark", code: 1)
                }
                guests.append(Double(after - before) / 1_000_000)
                hosts.append(host)
            }
            samples.append(Sample(speed: speed.rawValue, guestSeconds: guests.sorted()[1], hostSeconds: hosts.sorted()[1]))
        }
        return samples
    }

    static func text() throws -> String {
        let samples = try run()
        let baseline = samples[0]
        let verified = samples.dropFirst().allSatisfy {
            abs(baseline.guestSeconds / $0.guestSeconds - Double($0.speed)) <= Double($0.speed) * 0.15
        }
        var lines = [verified ? "CPU speed verified" : "CPU speed not verified",
                     "2,000,000 instructions; isolated 68040/25 MHz board.",
                     "Median of 3 runs; RAM result checked; no guest restart."]
        for sample in samples {
            lines.append(String(format: "%dx: %.4f guest s, %.4f host s; guest %.2fx, host %.2fx",
                                sample.speed, sample.guestSeconds, sample.hostSeconds,
                                baseline.guestSeconds / sample.guestSeconds, baseline.hostSeconds / sample.hostSeconds))
        }
        lines.append("Guest ratios verify timing, not host acceleration or all apps.")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Only COPY copies the host report; BENCH runs a bounded, isolated workload.
final class SystemInfoClipboardService: GuestService {
    private let report: SystemInfoReport
    private let copy: @MainActor @Sendable (String) -> Bool
    private var command = Data()
    private var finished = false
    private var send: (@Sendable (Data) -> Void)?
    private var close: (@Sendable () -> Void)?

    init(report: SystemInfoReport, copy: @escaping @MainActor @Sendable (String) -> Bool = { text in
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }) {
        self.report = report
        self.copy = copy
    }

    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        self.send = send
        self.close = close
    }

    func received(_ data: Data) {
        guard !finished else { return }
        let expected = Data("COPY\n".utf8)
        let timing = Data("TIME\n".utf8)
        let benchmark = Data("BENCH\n".utf8)
        guard data.count <= benchmark.count - command.count else {
            finished = true
            close?()
            return
        }
        command.append(data)
        guard [expected, timing, benchmark].contains(where: { $0.starts(with: command) }) else {
            finished = true
            close?()
            return
        }
        if command == timing || command == benchmark {
            finished = true
            let text: String
            if command == timing {
                text = String(format: "TIME %.9f\n", ProcessInfo.processInfo.systemUptime)
            } else {
                do { text = try SystemInfoBenchmark.text() }
                catch { text = "CPU speed not verified: isolated workload failed.\n" }
            }
            send?(Data(text.utf8))
            close?()
            return
        }
        guard command == expected else { return }
        finished = true
        let text = report.text, copy = copy, send = send, close = close
        Task { @MainActor in
            let success = copy(text)
            send?(Data((success ? "OK\n" : "ERROR\n").utf8))
            close?()
        }
    }

    func drained() {}
    func closed() { finished = true; send = nil; close = nil }
}
