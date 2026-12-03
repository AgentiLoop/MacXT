import Foundation
import Testing
@testable import MacXT

/// Opt-in probe of the supplied v66 ROM and NeXTSTEP 3.3 user.iso. The absolute
/// printf addresses are diagnostic hooks for these assets, not emulator behavior.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_DIAG"] != nil))
func diskBootExecutionDiagnostic() throws {
    let env = ProcessInfo.processInfo.environment
    let rom = try #require(env["MACXT_DIAG_ROM"])
    let media = try #require(env["MACXT_SCSI_MEDIA"])
    let target = try SCSITarget(url: URL(fileURLWithPath: media).appendingPathComponent("user.iso"), medium: .disk)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040, scsiTarget: target)
    var enteredLoader = false
    var enteredLowRAM = false
    var bootingSCSI = false
    var acceptedFIFO = [UInt8]()
    var trace = [UInt32]()
    do {
        for _ in 0..<150_000_000 {
            let pc = machine.cpu.programCounter
            if trace.count == 16 { trace.removeFirst() }
            trace.append(pc)
            if pc == 0x0438_0000 { enteredLoader = true }
            if enteredLoader && (0x0400_0000..<0x0438_0000).contains(pc) { enteredLowRAM = true }
            if pc == 0x0438_1C68 {
                let sp = machine.cpu.registerSnapshot.address[7]
                let pointer = try machine.bus.readLong(at: sp &+ 4)
                var bytes = [UInt8]()
                for offset in 0..<256 {
                    let byte = try machine.bus.readByte(at: pointer &+ UInt32(offset))
                    if byte == 0 { break }
                    bytes.append(byte)
                }
                let text = String(decoding: bytes, as: UTF8.self)
                print("Disk loader \(machine.instructions): \(text.debugDescription)")
                if text.contains("Booting from SCSI target") { bootingSCSI = true }
                // This diagnostic dump was the pre-fix transfer-pad failure path.
                if text == "sc: %s\n" {
                    Issue.record("Bootloader reported a SCSI controller error")
                    break
                }
            }
            // Asset-specific FIFO-write routine; record only completed instructions.
            let fifoValue: UInt8? = pc == 0x0408_1E44
                ? UInt8(truncatingIfNeeded: machine.cpu.registerSnapshot.data[2]) : nil
            if fifoValue != nil { #expect(try machine.bus.readWord(at: pc) == 0x1142) }
            try machine.run(instructions: 1)
            if let fifoValue { acceptedFIFO.append(fifoValue) }
            if machine.cpu.isStopped { break }
        }
    } catch MachineError.unmapped(let address, let write) {
        print("Unmapped disk boot access: $\(String(address, radix: 16)), write=\(write)")
        let instruction = try machine.bus.readWord(at: machine.cpu.programCounter)
        print("Boundary instruction: $\(String(instruction, radix: 16))")
        print("FIFO boundary CPU: \(machine.cpu.registerSnapshot)")
        Issue.record("Disk boot encountered an unsupported access")
    } catch {
        Issue.record("Unexpected disk boot failure: \(error)")
    }
    print("Disk boot boundary: instructions=\(machine.instructions), PC=$\(String(machine.cpu.programCounter, radix: 16)), trace=\(trace.map { String($0, radix: 16) })")
    print("Accepted floppy FIFO bytes: \(acceptedFIFO.map { String($0, radix: 16) })")
    #expect(enteredLoader && bootingSCSI && enteredLowRAM)
    // The final command must include both PERPENDICULAR MODE and its parameter.
    #expect(acceptedFIFO.count >= 2 && acceptedFIFO.suffix(2).first == 0x12)
    // Budget exhaustion is a bounded execution milestone, NOT verified OS boot.
    #expect(machine.instructions == 150_000_000 && !machine.cpu.isStopped)
}
