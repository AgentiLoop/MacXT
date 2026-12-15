import Foundation
import Testing
@testable import MacXTCore

// Opt-in v66 ROM diagnostic: external copyrighted assets are never bundled.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DIAG_ROM"] != nil))
func nvramROMBootDiagnostic() throws {
    let path = try #require(ProcessInfo.processInfo.environment["MACXT_DIAG_ROM"])
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: path)), model: .m68040)
    var messages = [String]()
    func string(at pointer: UInt32) throws -> String {
        var bytes = [UInt8]()
        for index in 0..<512 {
            let byte = try machine.bus.readByte(at: pointer &+ UInt32(index))
            if byte == 0 { break }
            bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    do {
        for _ in 0..<100_000_000 {
            let pc = machine.cpu.programCounter
            if pc == 0x0100_6770 || pc == 0x0100_685A {
                let sp = machine.cpu.registerSnapshot.address[7]
                let format = try string(at: machine.bus.readLong(at: sp &+ 4))
                var message = format
                if format.contains("Boot command: %s") {
                    message += " argument=" + (try string(at: machine.bus.readLong(at: sp &+ 8)))
                }
                if format.contains("Error code %x") {
                    message += " argument=" + String(try machine.bus.readLong(at: sp &+ 8), radix: 16)
                }
                messages.append(message)
                print("ROM \(machine.instructions): \(message.debugDescription)")
            }
            try machine.run(instructions: 1)
            if machine.cpu.isStopped { break }
        }
    } catch {
        print("ROM halted after \(machine.instructions): \(error), PC=" + String(machine.cpu.programCounter, radix: 16))
    }
    #expect(!messages.contains { $0.contains("non-volatile memory is uninitialized") })
    #expect(messages.contains { $0.contains("System test passed") })
    #expect(messages.contains { $0.contains("Boot command: %s") && $0.contains("argument=sd") })
    #expect(!messages.contains { $0.contains("Requesting BOOTP") })
}
