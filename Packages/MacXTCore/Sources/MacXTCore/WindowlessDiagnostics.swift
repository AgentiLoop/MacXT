// Opt-in windowless diagnostics adapted from MacXT2Headless's access summaries and PC history.
import Foundation
import MacXTMachine

final class WindowlessDiagnostics {
    struct Site: Hashable {
        let address: UInt32
        let pc: UInt32
        let bytes: Int
        let write: Bool
    }
    struct Summary {
        let firstInstruction: Int
        var count = 0
        var failures = 0
        var values: [UInt32] = []
    }

    let traceRegisters: Bool
    let stopAddress: UInt32?
    let loggedAddresses: Set<UInt32>
    let armsAfter: Int
    let registerStart: Int
    private(set) var summaries: [Site: Summary] = [:]
    private var recent = [UInt32](repeating: 0, count: 48)
    private var recentIndex = 0
    private var recentCount = 0
    private var previousPC: UInt32?
    private(set) var loggedHits = 0
    private(set) var stopped = false

    init(arguments: [String]) throws {
        func value(_ flag: String) throws -> String? {
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
                throw Windowless.Refusal(words: "\(flag) requires a value")
            }
            return arguments[index + 1]
        }
        func address(_ text: String, flag: String) throws -> UInt32 {
            let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
            guard let number = UInt32(digits, radix: 16) else {
                throw Windowless.Refusal(words: "\(flag) requires a 32-bit hexadecimal address")
            }
            return number
        }
        func count(_ flag: String) throws -> Int {
            guard let text = try value(flag) else { return 0 }
            guard let number = Int(text), number >= 0 else {
                throw Windowless.Refusal(words: "\(flag) requires a nonnegative instruction count")
            }
            return number
        }
        traceRegisters = arguments.contains("--trace-registers") || arguments.contains("--trace-registers-from")
        registerStart = try count("--trace-registers-from")
        stopAddress = try value("--stop-at").map { try address($0, flag: "--stop-at") }
        armsAfter = try count("--stop-after")
        var logged: Set<UInt32> = []
        for index in arguments.indices where arguments[index] == "--log-pc" {
            guard index + 1 < arguments.count else { throw Windowless.Refusal(words: "--log-pc requires an address") }
            logged.insert(try address(arguments[index + 1], flag: "--log-pc"))
        }
        loggedAddresses = logged
    }

    var enabled: Bool { traceRegisters || stopAddress != nil || !loggedAddresses.isEmpty }

    func record(_ access: RegisterAccess) {
        guard access.instruction >= registerStart else { return }
        let site = Site(address: access.address, pc: access.instructionAddress, bytes: access.byteCount, write: access.isWrite)
        var summary = summaries[site] ?? Summary(firstInstruction: access.instruction)
        summary.count += 1
        if access.failed { summary.failures += 1 }
        if access.isWrite, summary.values.count < 6 { summary.values.append(access.value) }
        summaries[site] = summary
    }

    /// A heuristic discontinuity, not a decoded branch: backward or more than ten bytes forward.
    func visit(pc: UInt32, instruction: Int, registers: Processor.Registers, output: (String) -> Void = { print($0) }) -> Bool {
        if let previousPC, pc < previousPC || pc > previousPC &+ 10 {
            recent[recentIndex] = previousPC
            recent[(recentIndex + 1) % recent.count] = pc
            recentIndex = (recentIndex + 2) % recent.count
            recentCount = min(recentCount + 2, recent.count)
        }
        previousPC = pc
        if instruction >= armsAfter, loggedAddresses.contains(pc), loggedHits < 400 {
            loggedHits += 1
            output("at \(Self.hex(pc)) after \(instruction): \(registers.description)")
        }
        if instruction >= armsAfter, pc == stopAddress {
            stopped = true
            output("Reached \(Self.hex(pc)) after \(instruction) instructions; recent apparent control flow (from -> to):")
            for (from, to) in recentFlow { output("  \(Self.hex(from)) -> \(Self.hex(to))") }
            output(registers.description)
            return false
        }
        return true
    }

    var recentFlow: [(UInt32, UInt32)] {
        let start = (recentIndex + recent.count - recentCount) % recent.count
        return stride(from: 0, to: recentCount, by: 2).map {
            (recent[(start + $0) % recent.count], recent[(start + $0 + 1) % recent.count])
        }
    }

    var report: [String] {
        summaries.sorted {
            let a = $0, b = $1
            return (a.value.firstInstruction, a.key.address, a.key.pc, a.key.bytes, a.key.write ? 1 : 0)
                < (b.value.firstInstruction, b.key.address, b.key.pc, b.key.bytes, b.key.write ? 1 : 0)
        }.map { site, summary in
            let values = summary.values.map(Self.hex).joined(separator: " ")
            return "\(summary.firstInstruction) pc \(Self.hex(site.pc)) \(site.write ? "write" : "read") \(Self.hex(site.address)) size \(site.bytes) x\(summary.count) failures=\(summary.failures)\(values.isEmpty ? "" : " values=" + values)"
        }
    }

    private static func hex(_ value: UInt32) -> String { String(format: "$%08X", value) }
}
