import MB8795Ethernet
import Foundation
import Testing
@testable import MacXTCore

@Test(arguments: MachineSpeed.allCases, MachineType.allCases)
func systemInfoDescribesRunningMachine(speed: MachineSpeed, board: MachineType) throws {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0, 0x10, 0, 0x01, 0, 0, 8])
    let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board, speed: speed)
    let text = SystemInfoReport(machine: machine).text
    #expect(text.hasPrefix("MacXT System Info\n"))
    #expect(text.contains("by Todd Bruss\n"))
    #expect(text.contains("CPU: Motorola 68040\n"))
    #expect(text.contains("Board: \(board.rawValue)\n"))
    #expect(text.contains("Super Charger: \(speed.rawValue)x (running machine)"))
    #expect(text.contains("CPU timing: \((board.isTurbo ? 50 : 25) * speed.rawValue) MHz equivalent"))
    #expect(text.contains("RAM: \(machine.bus.ram.count / (1024 * 1024)) MiB installed"))
    #expect(text.contains("Video RAM (CPU board): \(machine.bus.video.count / 1024) KiB"))
    #expect(text.contains("RAM speed: \(speed.rawValue)x CPU transfer budget (not physical MHz)"))
    #expect(text.contains("Video RAM speed: \(speed.rawValue)x CPU transfer budget"))
    let colors = machine.bus.color ? "4,096 colors (12-bit)" : "4 grayscale shades (2-bit)"
    #expect(text.contains("Screen (CPU board): \(machine.bus.screen.width) x \(machine.bus.screen.height)\n"))
    #expect(text.contains("Screen colors (CPU board): \(colors)\n"))
    #expect(text.contains("68040 integrated FPU"))
    #expect(text.contains("Bus speed: \(speed.rawValue)x CPU/NextBus transfer budget; device clocks fixed"))
    #expect(text.contains("Device timing: 1 microsecond ticks (unchanged by Super Charger)"))
    try machine.reset()
    #expect(SystemInfoReport(machine: machine).text == text)
}

@Test(arguments: Ethernet.speeds)
func systemInfoReportsNetworkSpeed(speed: Int) throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    machine.bus.networkSpeed = speed
    #expect(SystemInfoReport(machine: machine).text.contains("Network speed: \(speed) Mb/s (configured link)"))
}

@Test(arguments: CPUModel.allCases)
func systemInfoReportsConfiguredFPU(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: model)
    let text = SystemInfoReport(machine: machine).text
    #expect(text.contains("FPU: 68040 integrated FPU (emulated)\n"))
}

@Test(arguments: MachineSpeed.allCases)
func systemInfoServiceSendsOneBoundedReport(speed: MachineSpeed) throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040,
                                  dimensionROM: Data(repeating: 0, count: 128 * 1024), dimensionScreen: .hd, speed: speed)
    let report = SystemInfoReport(machine: machine)
    #expect(report.text.contains("NeXTdimension: Intel i860; \(speed.rawValue)x CPU/RAM/VRAM work budget"))
    #expect(report.text.contains("NeXTdimension video RAM: \((try #require(machine.bus.dimension)).board.vramBytes / 1024) KiB"))
    #expect(report.text.contains("NeXTdimension screen: 1920 x 1080\n"))
    #expect(report.text.contains("NeXTdimension colors: 16,777,216 colors (24-bit)\n"))
    #expect(report.text.utf8.count < 4095)
    #expect(report.text.split(separator: "\n").count <= 24)
    final class Received: @unchecked Sendable {
        var data = Data()
        var closed = false
    }
    let received = Received()
    let service = SystemInfoService(report: report)
    service.opened(send: { received.data.append($0) }, close: { received.closed = true })
    #expect(String(decoding: received.data, as: UTF8.self) == report.text)
    #expect(received.closed)
    service.received(Data("ignored".utf8))
    service.drained()
    service.closed()
    #expect(String(decoding: received.data, as: UTF8.self) == report.text)
}

@MainActor @Test func systemInfoCopyPutsOnlyTheHostReportOnTheMacClipboard() async throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    let report = SystemInfoReport(machine: machine)
    final class Box: @unchecked Sendable {
        var copied: [String] = []
        var sent = Data()
        var closed = false
    }
    let box = Box()
    func service() -> SystemInfoClipboardService {
        let service = SystemInfoClipboardService(report: report) { box.copied.append($0); return true }
        service.opened(send: { box.sent.append($0) }, close: { box.closed = true })
        return service
    }
    // Split across segments, as TCP may deliver it.
    let copy = service()
    copy.received(Data("CO".utf8))
    copy.received(Data("PY\n".utf8))
    for _ in 0..<100 where !box.closed { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(box.copied == [report.text])
    #expect(String(decoding: box.sent, as: UTF8.self) == "OK\n" && box.closed)
    // Anything else, including guest text, copies nothing.
    for input in ["PASTE\n", "COPY\nextra", "copy\n"] {
        box.closed = false
        service().received(Data(input.utf8))
        #expect(box.closed)
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(box.copied == [report.text])
}
@MainActor @Test func systemInfoCopyIncludesGuestDiskAndBenchmarkResults() async throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    let report = SystemInfoReport(machine: machine)
    let complete = report.text + "Boot (HOME) read: 12.34 MiB/s\nBoot (HOME) write: 5.67 MiB/s\nSeparate SSD (/pvdata): not mounted.\nSSD root uses the Boot (HOME) measurements above.\nMeasured CPU: 2.01x versus 1x\nHost elapsed: 0.123 seconds\n8 MiB per disk; read verified untimed.\n"
    let wire = Data("COPY \(complete.utf8.count)\n\(complete)".utf8)
    final class Box: @unchecked Sendable {
        var copied: [String] = []
        var sent = Data()
        var closed = false
    }
    for size in [1, 7, wire.count] {
        let box = Box()
        let service = SystemInfoClipboardService(report: report) { box.copied.append($0); return true }
        service.opened(send: { box.sent.append($0) }, close: { box.closed = true })
        for offset in stride(from: 0, to: wire.count, by: size) {
            service.received(wire.subdata(in: offset..<min(offset + size, wire.count)))
        }
        for _ in 0..<100 where !box.closed { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(box.copied == [complete])
        #expect(box.sent == Data("OK\n".utf8) && box.closed)
        service.received(wire)
        #expect(box.copied.count == 1)
    }
}

@MainActor @Test func systemInfoCopyRejectsInvalidOrIncompleteGuestReports() async throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    let report = SystemInfoReport(machine: machine)
    let invalid = [Data("COPY 0\n".utf8), Data("COPY 8193\n".utf8), Data("COPY -1\n".utf8),
                   Data("COPY nope\n".utf8), Data("COPY 3\nabc".utf8), Data("COPY 2\nabc".utf8),
                   Data("COPY 18\nMacXT System Info\n".utf8) + Data([0]),
                   Data("COPY 18\nMacXT System Info\n".utf8) + Data([255]),
                   Data(repeating: 65, count: 8209)]
    for input in invalid {
        final class Box: @unchecked Sendable { var closed = false }
        let box = Box()
        let service = SystemInfoClipboardService(report: report) { _ in
            Issue.record("Invalid report reached clipboard"); return false
        }
        service.opened(send: { _ in }, close: { box.closed = true })
        service.received(input)
        #expect(box.closed)
    }
    let incomplete = SystemInfoClipboardService(report: report) { _ in
        Issue.record("Incomplete report reached clipboard"); return false
    }
    incomplete.opened(send: { _ in }, close: {})
    incomplete.received(Data("COPY 100\nMacXT System Info\n".utf8))
    incomplete.closed()
    incomplete.received(Data(repeating: 65, count: 82))
    try await Task.sleep(nanoseconds: 50_000_000)
}



@Test func systemInfoHostTimingDoesNotCopyGuestText() throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    final class Box: @unchecked Sendable {
        var sent = Data()
        var closed = false
    }
    let box = Box()
    let service = SystemInfoClipboardService(report: SystemInfoReport(machine: machine)) { _ in
        Issue.record("Timing requests must not touch the clipboard")
        return false
    }
    let before = ProcessInfo.processInfo.systemUptime
    service.opened(send: { box.sent.append($0) }, close: { box.closed = true })
    service.received(Data("TI".utf8))
    #expect(box.sent.isEmpty && !box.closed)
    service.received(Data("ME\n".utf8))
    let after = ProcessInfo.processInfo.systemUptime
    let parts = String(decoding: box.sent, as: UTF8.self).split(whereSeparator: { $0.isWhitespace })
    #expect(parts.count == 2 && parts.first == "TIME" && box.closed)
    let time = try #require(parts.count == 2 ? Double(parts[1]) : nil)
    #expect(time >= before && time <= after)
    let sent = box.sent
    service.received(Data("COPY\n".utf8))
    #expect(box.sent == sent)
}

@Test func systemInfoBenchmarkRunsFixedInstructionsWithoutRestart() throws {
    let samples = try SystemInfoBenchmark.run()
    #expect(samples.map(\.speed) == [1, 2, 4])
    for sample in samples {
        #expect(sample.hostSeconds > 0)
        #expect(abs(samples[0].guestSeconds / sample.guestSeconds - Double(sample.speed)) < 0.01)
        print("FIXED CPU \(SystemInfoBenchmark.instructions) instructions: \(sample.speed)x, guest \(sample.guestSeconds)s, host \(sample.hostSeconds)s")
    }
}

@Test func systemInfoBenchmarkCommandIsBoundedAndDoesNotCopy() throws {
    let machine = try NeXTMachine(rom: Data(repeating: 0, count: 128 * 1024), model: .m68040)
    final class Box: @unchecked Sendable { var data = Data(); var closed = false }
    let box = Box()
    let service = SystemInfoClipboardService(report: SystemInfoReport(machine: machine)) { _ in
        Issue.record("Benchmark must not copy"); return false
    }
    service.opened(send: { box.data.append($0) }, close: { box.closed = true })
    service.received(Data("BEN".utf8))
    #expect(box.data.isEmpty && !box.closed)
    service.received(Data("CH\n".utf8))
    let text = String(decoding: box.data, as: UTF8.self)
    #expect(text.hasPrefix("CPU speed verified\n"))
    #expect(text.contains("2,000,000 instructions") && text.contains("no guest restart"))
    #expect(box.closed && box.data.count < 2048)
    service.received(Data("BENCH\n".utf8))
    #expect(String(decoding: box.data, as: UTF8.self) == text)
    #expect(machine.instructions == 0)
}
