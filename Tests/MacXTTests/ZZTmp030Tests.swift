// TEMPORARY exploration (not to be committed).
import Foundation
import Testing
@testable import MacXT

/// Runs the 68030 to MACXT_030_SKIP instructions, then single-steps and prints changes of
/// privilege, bus errors and what the kernel logs, until MACXT_030_LIMIT.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_030_HD"] != nil))
func exploreTmp030() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_030_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68030/Rev_1.2.BIN"
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68030,
                                  scsiTargets: [0: hd], floppyDrive: false)
    let limit = Int(env["MACXT_030_LIMIT"] ?? "124000000") ?? 124_000_000
    let skip = Int(env["MACXT_030_SKIP"] ?? "122000000") ?? 122_000_000
    let most = Int(env["MACXT_030_EVENTS"] ?? "120") ?? 120
    var count = 0
    while count < skip { try machine.run(instructions: 1); count += 1 }
    var handler: UInt32 = 0xFFFF_FFFF
    var events = 0
    var logged = guestKernelLog(machine).count
    var wasUser = false
    func hex(_ values: [UInt32]) -> String { values.map { String($0, radix: 16) }.joined(separator: " ") }
    // TC $82D07750: 8 KiB pages, indices of 7, 7 and 5 bits, short descriptors.
    func physical(_ address: UInt32, root: UInt64) -> UInt32? {
        var table = UInt32(truncatingIfNeeded: root) & 0xFFFF_FFF0
        var shift: UInt32 = 25
        for bits: UInt32 in [7, 7, 5] {
            guard let descriptor = try? machine.bus.readLong(at: table &+ ((address >> shift) & ((1 << bits) - 1)) * 4) else { return nil }
            switch descriptor & 3 {
            case 0: return nil
            case 1: return (descriptor & 0xFFFF_FF00 & ~((1 << shift) - 1)) | (address & ((1 << shift) - 1))
            default: table = descriptor & 0xFFFF_FFF0
            }
            if shift == 13 { return nil }
            shift -= bits == 7 && shift == 25 ? 7 : 5
        }
        return nil
    }
    var dumped = false
    while count < limit, events < most {
        guard case .m68030(let before) = machine.cpu else { break }
        if count % 20_000 == 0 {
            handler = (try? machine.bus.readLong(at: before.vectorBaseRegister &+ 8)) ?? 0xFFFF_FFFF
            let log = guestKernelLog(machine)
            if log.count != logged {
                print("030 LOG at \(count): " + log.suffix(log.count - logged).replacingOccurrences(of: "\n", with: " ¶ "))
                logged = log.count
            }
        }
        try machine.run(instructions: 1)
        count += 1
        guard case .m68030(let after) = machine.cpu else { break }
        let user = after.statusRegister & 0x2000 == 0
        if user != wasUser {
            events += 1
            print(String(format: "030 %@ at %d: PC $%08X -> $%08X SR %04X -> %04X A7 $%08X", user ? "TO USER" : "TO SUPERVISOR", count,
                         before.programCounter, after.programCounter, before.statusRegister, after.statusRegister, after[address: 7]))
            wasUser = user
        }
        if after.programCounter == handler {
            events += 1
            let frame = after[address: 7]
            var words = ""
            for offset in stride(from: UInt32(0), to: 32, by: 2) {
                let at = physical(frame &+ offset, root: before.supervisorRootPointer)
                words += at.flatMap { try? machine.bus.readWord(at: $0) }.map { String(format: "%04x ", $0) } ?? "---- "
            }
            if !dumped, let out = env["MACXT_030_DUMP"] {
                dumped = true
                var bytes = [UInt8]()
                for address in UInt32(0x0400_1400)..<0x0400_1800 { bytes.append((try? machine.bus.readByte(at: address)) ?? 0) }
                try Data(bytes).write(to: URL(fileURLWithPath: out))
            }
            print(String(format: "030 BERR at %d from PC $%08X SR %04X SFC %d DFC %d TC %08X CRP %016llX SRP %016llX", count, before.programCounter,
                         before.statusRegister, before.sourceFunctionCode, before.destinationFunctionCode,
                         before.translationControlRegister, before.cpuRootPointer, before.supervisorRootPointer))
            print("030      D " + hex((0..<8).map { before[data: $0] }) + " A " + hex((0..<8).map { before[address: $0] }))
            print(String(format: "030      frame at $%08X: %@", frame, words))
        }
    }
    print("030 ended after \(count) instructions, PC $\(String(machine.cpu.programCounter, radix: 16))")
    print("030 TEXT " + (try guestScreenText(machine, savingTo: env["MACXT_030_PNG"])).joined(separator: " | "))
}
