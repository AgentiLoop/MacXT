// Clean-room guest services on gateway ports 3334/3335: system report, clipboard copy,
// uptime and speed benchmark, written from CLEANROOM_SPEC.md (3.10) only.

import AppKit
import Foundation
import NeXTdimension
import UserModeNetwork

/// A plain-text description of a machine as built, for the guest's System Info app.
struct SystemInfoReport: Sendable {
    static let port: UInt16 = 3334
    static let clipboardPort: UInt16 = 3335

    let text: String

    init(machine: NeXTMachine) {
        let bus = machine.bus
        let factor = "\(bus.speed.rawValue)x"
        var sheet = Sheet()
        sheet.add("MacXT System Info")
        sheet.add("by Todd Bruss")
        sheet.add("CPU", "Motorola 68040")
        sheet.add("Board", MachineType(color: bus.color, turbo: bus.turbo).rawValue)
        sheet.add("Super Charger", "\(factor) (running machine)")
        sheet.add("CPU timing", "\(bus.cpuFrequencyMHz) MHz equivalent")
        sheet.add("Timing model", "4 clocks/instruction; not measured CPU MHz")
        sheet.add("Instruction budget", "\(Double(bus.instructionsPerSecond) / 1_000_000) million/device second")
        sheet.add("RAM", "\(bus.ram.count >> 20) MiB installed")
        sheet.add("RAM speed", "\(factor) CPU transfer budget (not physical MHz)")
        sheet.add("FPU", "68040 integrated FPU (emulated)")
        sheet.add("FPU speed", "no independent clock model")
        sheet.add("Video RAM (CPU board)", "\(bus.video.count >> 10) KiB")
        sheet.add("Screen (CPU board)", Self.size(bus.screen))
        sheet.add("Screen colors (CPU board)", bus.color ? "4,096 colors (12-bit)" : "4 grayscale shades (2-bit)")
        sheet.add("Video RAM speed", "\(factor) CPU transfer budget")
        sheet.add("Network speed", "\(bus.networkSpeed) Mb/s (configured link)")
        sheet.add("Bus speed", "\(factor) CPU/NextBus transfer budget; device clocks fixed")
        sheet.add("Device timing", "1 microsecond ticks (unchanged by Super Charger)")
        if let board = bus.dimension?.board {
            sheet.add("NeXTdimension", "Intel i860; \(factor) CPU/RAM/VRAM work budget")
            sheet.add("NeXTdimension video RAM", "\(board.vramBytes >> 10) KiB")
            sheet.add("NeXTdimension screen", Self.size(board.screen))
            sheet.add("NeXTdimension colors", "16,777,216 colors (24-bit)")
        }
        sheet.add("Disk speed", "SCSI DMA \(bus.speed.scsiBurstBytes)-byte burst every instruction")
        text = sheet.text
    }

    private struct Sheet {
        private(set) var text = ""
        mutating func add(_ line: String) { text += line + "\n" }
        mutating func add(_ label: String, _ value: String) { add(label + ": " + value) }
    }

    private static func size(_ screen: ScreenSize) -> String { "\(screen.width) x \(screen.height)" }


}

/// Port 3334: the report, once, then the connection ends.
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

/// A fixed workload run on fresh, isolated machines at each Super Charger speed, checking
/// that guest time shrinks by the speed factor.
enum SystemInfoBenchmark {
    static let instructions = 2_000_000

    struct Sample {
        let speed: Int
        let guestSeconds: Double
        let hostSeconds: Double
    }

    struct Failure: Error {}

    private static let warmUp = 20_000
    private static let repeats = 3
    private static let counterAddress = 0x200

    /// Reset vectors, then `ADDQ.L #1,$04000200` and a short branch back to it, at $100.
    private static let rom: Data = {
        var image = [UInt8](repeating: 0, count: 128 * 1024)
        let vectors: [UInt8] = [0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00]
        let loop: [UInt8] = [0x52, 0xB9, 0x04, 0x00, 0x02, 0x00, 0x60, 0xF8]
        image.replaceSubrange(0..<8, with: vectors)
        image.replaceSubrange(0x100..<0x108, with: loop)
        return Data(image)
    }()

    static func run() throws -> [Sample] {
        try MachineSpeed.allCases.map { speed in
            let trials = try (0..<repeats).map { _ in try trial(speed) }
            return Sample(speed: speed.rawValue,
                          guestSeconds: median(trials.map(\.guest)),
                          hostSeconds: median(trials.map(\.host)))
        }
    }

    static func text() throws -> String {
        let samples = try run()
        guard let base = samples.first else { throw Failure() }
        let verified = samples.dropFirst().allSatisfy { sample in
            let ratio = base.guestSeconds / sample.guestSeconds
            return abs(ratio - Double(sample.speed)) <= 0.15 * Double(sample.speed)
        }
        var lines = [verified ? "CPU speed verified" : "CPU speed not verified",
                     "2,000,000 instructions; isolated 68040/25 MHz board.",
                     "Median of 3 runs; RAM result checked; no guest restart."]
        for sample in samples {
            lines.append(String(format: "%dx: %.4f guest s, %.4f host s; guest %.2fx, host %.2fx",
                                sample.speed, sample.guestSeconds, sample.hostSeconds,
                                base.guestSeconds / sample.guestSeconds, base.hostSeconds / sample.hostSeconds))
        }
        lines.append("Guest ratios verify timing, not host acceleration or all apps.")
        return lines.map { $0 + "\n" }.joined()
    }

    private static func trial(_ speed: MachineSpeed) throws -> (guest: Double, host: Double) {
        let machine = try NeXTMachine(rom: rom, model: .m68040, speed: speed)
        try machine.run(instructions: warmUp, skippingIdle: true)
        let counter = loopCount(machine), ticks = try eventCounter(machine), executed = machine.instructions
        let started = ProcessInfo.processInfo.systemUptime
        try machine.run(instructions: instructions, skippingIdle: true)
        let host = ProcessInfo.processInfo.systemUptime - started
        let elapsed = try eventCounter(machine) &- ticks
        guard machine.instructions - executed == instructions, machine.idleInstructions == 0,
              loopCount(machine) == counter &+ UInt32(instructions / 2), elapsed > 0 else { throw Failure() }
        return (Double(elapsed) / 1_000_000, host)
    }

    private static func loopCount(_ machine: NeXTMachine) -> UInt32 {
        machine.bus.ram[counterAddress..<counterAddress + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func eventCounter(_ machine: NeXTMachine) throws -> UInt32 {
        try machine.bus.readLong(at: 0x0201_A000)
    }

    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
}

/// Port 3335: COPY copies the host report; COPY <bytes> accepts a bounded complete
/// guest report. TIME answers host uptime; BENCH runs `SystemInfoBenchmark`.
final class SystemInfoClipboardService: GuestService {
    private static let maximumReport = 8192

    private let report: SystemInfoReport
    private let copy: @MainActor @Sendable (String) -> Bool
    private var typed = Data()
    private var payloadLength: Int?
    private var done = false
    private var reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void)?

    init(report: SystemInfoReport, copy: @escaping @MainActor @Sendable (String) -> Bool = { text in
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }) {
        self.report = report
        self.copy = copy
    }

    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) {
        reply = (send, close)
    }

    func received(_ data: Data) {
        guard !done, let reply else { return }
        guard data.count <= Self.maximumReport + 16 - typed.count else { return finish(reply, with: nil) }
        typed += data
        if payloadLength == nil {
            guard let newline = typed.firstIndex(of: 10) else {
                if typed.count > 15 { finish(reply, with: nil) }
                return
            }
            guard let command = String(data: typed.prefix(upTo: newline), encoding: .utf8) else {
                return finish(reply, with: nil)
            }
            let body = Data(typed.suffix(from: typed.index(after: newline)))
            if command.hasPrefix("COPY ") {
                let digits = command.dropFirst(5)
                guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      let length = Int(digits), length > 0, length <= Self.maximumReport else {
                    return finish(reply, with: nil)
                }
                payloadLength = length
                typed = body
            } else {
                guard body.isEmpty else { return finish(reply, with: nil) }
                switch command {
                case "TIME":
                    finish(reply, with: String(format: "TIME %.9f\n", ProcessInfo.processInfo.systemUptime))
                case "BENCH":
                    finish(reply, with: (try? SystemInfoBenchmark.text()) ?? "CPU speed not verified: isolated workload failed.\n")
                case "COPY":
                    copyReport(report.text, reply: reply)
                default:
                    finish(reply, with: nil)
                }
                return
            }
        }
        guard let length = payloadLength else { return }
        guard typed.count <= length else { return finish(reply, with: nil) }
        guard typed.count == length else { return }
        guard let text = String(data: typed, encoding: .utf8),
              text.hasPrefix("MacXT System Info\n"), !text.utf8.contains(0) else {
            return finish(reply, with: nil)
        }
        copyReport(text, reply: reply)
    }

    private func copyReport(_ text: String, reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void)) {
        done = true
        let copy = self.copy
        Task { @MainActor in
            reply.send(Data((copy(text) ? "OK\n" : "ERROR\n").utf8))
            reply.close()
        }
    }

    private func finish(_ reply: (send: @Sendable (Data) -> Void, close: @Sendable () -> Void), with answer: String?) {
        done = true
        if let answer { reply.send(Data(answer.utf8)) }
        reply.close()
    }

    func drained() {}

    func closed() {
        done = true
        reply = nil
    }
}
