import Foundation

/// A snapshot of the running machine, not the settings for its next start.
struct SystemInfoReport: Sendable {
    static let port: UInt16 = 3334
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
            "CPU timing: \(NeXTBus.clocksPerMicrosecond * bus.speed.rawValue) MHz equivalent",
            "Timing model: 4 clocks/instruction; not measured CPU MHz",
            "Instruction budget: \(6.25 * Double(bus.speed.rawValue)) million/device second",
            "RAM: \(bus.ram.count / (1024 * 1024)) MiB installed",
            "RAM speed: \(bus.speed.rawValue)x CPU transfer budget (not physical MHz)",
            "FPU: \(fpu)",
            "FPU speed: no independent clock model",
            "Video RAM (CPU board): \(bus.video.count / 1024) KiB",
            "Screen (CPU board): \(bus.screen.width) x \(bus.screen.height); \(bus.color ? "4,096 colors (12-bit)" : "4 grayscale shades (2-bit)")",
            "Video RAM speed: \(bus.speed.rawValue)x CPU transfer budget",
            "Network speed: \(bus.networkSpeed) Mb/s (configured link)",
            "Bus speed: \(bus.speed.rawValue)x CPU/NextBus transfer budget; device clocks fixed",
            "Peripheral timebase: \(NeXTBus.clocksPerMicrosecond) MHz (unchanged by Super Charger)"
        ]
        if let board = bus.dimension?.board {
            lines += ["NeXTdimension: Intel i860; \(bus.speed.rawValue)x CPU/RAM/VRAM work budget",
                      "NeXTdimension video RAM: \(board.vramBytes / 1024) KiB",
                      "NeXTdimension screen: \(board.screen.width) x \(board.screen.height); 16,777,216 colors (24-bit)"]
        }
        lines.append("Configured emulation values, not host performance measurements.")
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
