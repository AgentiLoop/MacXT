// Clean-room system report for the guest's System Info app, written from CLEANROOM_SPEC.md
// (3.10) only. The gateway services that send it are in MacXTPlus/SystemInfoHost.

import Foundation
import GuestScreen
import NeXTdimension
import SystemInfoHost

/// A plain-text description of a machine as built, for the guest's System Info app.
struct SystemInfoReport: Sendable {
    static let port = SystemInfoService.port
    static let clipboardPort = SystemInfoClipboardService.port

    let text: String

    init(machine: NeXTMachine) {
        let bus = machine.bus
        var sheet = Sheet()
        sheet.add("MacXT System Info")
        sheet.add("by Todd Bruss")
        sheet.add("CPU", "Motorola 68040")
        sheet.add("Board", MachineType(color: bus.color, turbo: bus.turbo).rawValue)
        sheet.add("CPU timing", "\(NeXTBus.cpuFrequencyMHz(turbo: bus.turbo)) MHz equivalent")
        sheet.add("Timing model", "4 clocks/instruction; not measured CPU MHz")
        sheet.add("Instruction budget", "\(Double(bus.instructionsPerSecond) / 1_000_000) million/device second")
        sheet.add("RAM", "\(bus.ram.count >> 20) MiB installed")
        sheet.add("FPU", "68040 integrated FPU (emulated)")
        sheet.add("FPU speed", "no independent clock model")
        sheet.add("Video RAM (CPU board)", "\(bus.video.count >> 10) KiB")
        sheet.add("Screen (CPU board)", Self.size(bus.screen))
        sheet.add("Screen colors (CPU board)", bus.color ? "4,096 colors (12-bit)" : "4 grayscale shades (2-bit)")
        sheet.add("Network speed", "\(bus.networkSpeed) Mb/s (configured link)")
        sheet.add("Device timing", "1 microsecond ticks")
        if let dimension = bus.dimension {
            let board = dimension.board
            sheet.add("NeXTdimension", "Intel i860")
            sheet.add("NeXTdimension clock", "\(dimension.instructionsPerMicrosecond) MHz equivalent")
            sheet.add("NeXTdimension video RAM", "\(board.vramBytes >> 10) KiB")
            sheet.add("NeXTdimension screen", Self.size(board.screen))
            sheet.add("NeXTdimension colors", "16,777,216 colors (24-bit)")
        }
        sheet.add("Disk speed", "SCSI DMA 16-byte burst every instruction")
        text = sheet.text
    }

    private struct Sheet {
        private(set) var text = ""
        mutating func add(_ line: String) { text += line + "\n" }
        mutating func add(_ label: String, _ value: String) { add(label + ": " + value) }
    }

    private static func size(_ screen: ScreenSize) -> String { "\(screen.width) x \(screen.height)" }
}


extension SystemInfoService {
    convenience init(report: SystemInfoReport) { self.init(text: report.text) }
}

extension SystemInfoClipboardService {
    convenience init(report: SystemInfoReport) { self.init(text: report.text) }

    convenience init(report: SystemInfoReport, copy: @escaping @MainActor @Sendable (String) -> Bool) {
        self.init(text: report.text, copy: copy)
    }
}
