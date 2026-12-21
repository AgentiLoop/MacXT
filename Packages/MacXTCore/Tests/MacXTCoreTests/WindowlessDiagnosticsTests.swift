import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func diagnosticRegisters() -> Processor.Registers {
    Processor.Registers(data: Array(repeating: 0, count: 8), address: Array(repeating: 0, count: 8), status: 0x2700)
}

@Test func windowlessDiagnosticOptions() throws {
    #expect(try !WindowlessDiagnostics(arguments: []).enabled)
    let options = try WindowlessDiagnostics(arguments: ["--trace-registers-from", "12", "--stop-at", "0XABCDEF", "--stop-after", "5", "--log-pc", "100", "--log-pc", "200"])
    #expect(options.traceRegisters)
    #expect(options.registerStart == 12)
    #expect(options.stopAddress == 0xABCDEF)
    #expect(options.armsAfter == 5)
    #expect(options.loggedAddresses == [0x100, 0x200])
    for arguments in [["--stop-at"], ["--stop-at", "100000000"], ["--stop-at", "no"],
                      ["--stop-after", "-1"], ["--trace-registers-from", "bad"],
                      ["--trace-registers-from", "--stop-at", "100"], ["--log-pc"], ["--log-pc", "--trace-registers"]] {
        #expect(throws: Windowless.Refusal.self) { try WindowlessDiagnostics(arguments: arguments) }
    }
}

@Test func windowlessDiagnosticSummaries() throws {
    let diagnostics = try WindowlessDiagnostics(arguments: ["--trace-registers-from", "10"])
    func access(_ instruction: Int, pc: UInt32 = 0x100, bytes: Int = 4, write: Bool = true, failed: Bool = false) -> RegisterAccess {
        RegisterAccess(address: 0x0200_7800, instructionAddress: pc, instruction: instruction,
                       byteCount: bytes, isWrite: write, value: UInt32(instruction), failed: failed)
    }
    diagnostics.record(access(9))
    #expect(diagnostics.summaries.isEmpty)
    for instruction in 10..<20 { diagnostics.record(access(instruction, failed: instruction == 19)) }
    diagnostics.record(access(10, pc: 0x102))
    diagnostics.record(access(10, bytes: 2))
    diagnostics.record(access(10, write: false))
    #expect(diagnostics.summaries.count == 4)
    let summary = try #require(diagnostics.summaries[.init(address: 0x0200_7800, pc: 0x100, bytes: 4, write: true)])
    #expect(summary.count == 10)
    #expect(summary.failures == 1)
    #expect(summary.firstInstruction == 10)
    #expect(summary.values == [10, 11, 12, 13, 14, 15])
    #expect(diagnostics.report == [
        "10 pc $00000100 write $02007800 size 2 x1 failures=0 values=$0000000A",
        "10 pc $00000100 read $02007800 size 4 x1 failures=0",
        "10 pc $00000100 write $02007800 size 4 x10 failures=1 values=$0000000A $0000000B $0000000C $0000000D $0000000E $0000000F",
        "10 pc $00000102 write $02007800 size 4 x1 failures=0 values=$0000000A"
    ])
}

@Test func windowlessDiagnosticHistoryIsOrderedAndBounded() throws {
    let diagnostics = try WindowlessDiagnostics(arguments: ["--stop-at", "1000"])
    let registers = diagnosticRegisters()
    for pc: UInt32 in [0x100, 0x102, 0x10C] {
        #expect(diagnostics.visit(pc: pc, instruction: 0, registers: registers, output: { _ in }))
    }
    #expect(diagnostics.recentFlow.isEmpty)
    _ = diagnostics.visit(pc: 0x100, instruction: 1, registers: registers, output: { _ in })
    #expect(diagnostics.recentFlow.first?.0 == 0x10C)
    #expect(diagnostics.recentFlow.first?.1 == 0x100)
    for i in 1...30 {
        _ = diagnostics.visit(pc: UInt32(0x100 + i * 32), instruction: i, registers: registers, output: { _ in })
    }
    #expect(diagnostics.recentFlow.count == 24)
    #expect(diagnostics.recentFlow.first?.0 == 0x1C0)
    #expect(diagnostics.recentFlow.first?.1 == 0x1E0)
    #expect(diagnostics.recentFlow.last?.1 == 0x4C0)
    var output: [String] = []
    #expect(!diagnostics.visit(pc: 0x1000, instruction: 31, registers: registers, output: { output.append($0) }))
    #expect(diagnostics.stopped)
    #expect(output.count == 26)
    #expect(output[0].contains("recent apparent control flow"))
    #expect(output.last == registers.description)
}

@Test func windowlessDiagnosticLoggingCapAndArming() throws {
    let diagnostics = try WindowlessDiagnostics(arguments: ["--log-pc", "100", "--log-pc", "200", "--stop-after", "10", "--stop-at", "300"])
    let registers = diagnosticRegisters()
    var output: [String] = []
    #expect(diagnostics.visit(pc: 0x300, instruction: 0, registers: registers, output: { output.append($0) }))
    for i in 0..<500 {
        _ = diagnostics.visit(pc: i.isMultiple(of: 2) ? 0x100 : 0x200, instruction: i, registers: registers, output: { output.append($0) })
    }
    #expect(diagnostics.loggedHits == 400)
    #expect(output.count == 400)
    #expect(output.first?.contains("after 10:") == true)
    #expect(output.last?.contains("after 409:") == true)
    #expect(!diagnostics.visit(pc: 0x300, instruction: 500, registers: registers, output: { _ in }))
}

private func withDiagnosticROM(_ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-diagnostics-\(UUID().uuidString).rom")
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    // MOVE.L $02007800,D0; BRA back.
    rom.replaceSubrange(0x100..<0x108, with: [0x20, 0x39, 0x02, 0, 0x78, 0, 0x60, 0xF8])
    try rom.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

@Test @MainActor func windowlessDiagnosticRunStopsAndReports() throws {
    try withDiagnosticROM { rom in
        let runner = try Windowless(arguments: ["--rom", rom.path, "--instructions", "1000", "--no-cd-drive",
            "--trace-registers-from", "2", "--stop-at", "106", "--stop-after", "4", "--log-pc", "100", "--efficiency", "all", "--jit"])
        #expect(runner.run() == .diagnostic)
        #expect(runner.machine.instructions == 5)
        #expect(runner.machine.programCounter == 0x106)
        #expect(runner.diagnostics.loggedHits == 1)
        #expect(runner.diagnostics.summaries.count == 1)
        #expect(runner.diagnostics.summaries.values.first?.count == 2)
        #expect(runner.diagnostics.summaries.values.first?.firstInstruction == 2)
        #expect(runner.machine.blocks?.runs ?? 0 == 0)
        #expect(Windowless.Ending.diagnostic.status == 0)
    }
}

@Test @MainActor func windowlessDiagnosticDisabledAndNoRetainCycle() throws {
    try withDiagnosticROM { rom in
        let runner = try Windowless(arguments: ["--rom", rom.path, "--instructions", "10", "--no-cd-drive"])
        #expect(runner.machine.beforeInstruction == nil)
        #expect(runner.machine.registerAccessObserver == nil)
        #expect(runner.run() == .budget)
        #expect(runner.machine.instructions == 10)
        weak var retained: NeXTMachine?
        do {
            let diagnostic = try Windowless(arguments: ["--rom", rom.path, "--instructions", "10", "--no-cd-drive", "--stop-at", "100"])
            retained = diagnostic.machine
            #expect(diagnostic.run() == .diagnostic)
            #expect(diagnostic.machine.instructions == 0)
        }
        #expect(retained == nil)
    }
}

@Test @MainActor func windowlessDiagnosticStopEndsScript() throws {
    try withDiagnosticROM { rom in
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-diagnostic-script-\(UUID().uuidString).txt")
        try "wait 1\nkey 4A\nwait 1\n".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        let runner = try Windowless(arguments: ["--rom", rom.path, "--script", script.path, "--no-cd-drive", "--stop-at", "106"])
        #expect(runner.run() == .diagnostic)
        #expect(runner.machine.instructions == 1)
    }
}
