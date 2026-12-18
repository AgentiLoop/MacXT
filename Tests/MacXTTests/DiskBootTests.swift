import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// Opt-in probe of the supplied v66 ROM and NeXTSTEP 3.3 user.iso. The absolute
/// printf addresses are diagnostic hooks for these assets, not emulator behavior.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BOOT_DIAG"] != nil))
func diskBootExecutionDiagnostic() throws {
    let env = ProcessInfo.processInfo.environment
    let rom = try #require(env["MACXT_DIAG_ROM"])
    let media = try #require(env["MACXT_SCSI_MEDIA"])
    let target = try SCSITarget(url: URL(fileURLWithPath: media).appendingPathComponent("user.iso"), medium: .disk)
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040, scsiTargets: [0: target])
    var enteredLoader = false
    var enteredLowRAM = false
    var bootingSCSI = false
    var acceptedFIFO = [UInt8]()
    var trace = [UInt32]()
    var delayIterations = 0
    var delayReturns = 0
    var lateDelayReturns = 0
    var lateElapsed = [UInt32]()
    var lateCallers = [UInt32]()
    var waitSamples = [[UInt8]]()
    do {
        for _ in 0..<150_000_000 {
            let pc = machine.cpu.programCounter
            // Asset-specific outer wait: bit 0 at A3+$67 controls its retry loop.
            // A4 identifies the request whose target/LUN live at offsets $1C/$1D.
            if enteredLowRAM {
                if pc == 0x0401_46BA {
                    let registers = machine.cpu.registerSnapshot
                    let sample = try [
                        machine.bus.readByte(at: registers.address[3] + 0x67),
                        machine.bus.readByte(at: registers.address[4] + 0x1C),
                        machine.bus.readByte(at: registers.address[4] + 0x1D)
                    ]
                    if waitSamples.last != sample {
                        waitSamples.append(sample)
                        print("Selection wait at \(machine.instructions): \(sample)")
                    }
                }
            }
            // Asset-specific event-counter delay loop. Count returns, not just PCs:
            // repeated visits alone cannot distinguish a delay from a stuck timer.
            if pc == 0x0409_F592 { delayIterations += 1 }
            if pc == 0x0409_F5DA {
                delayReturns += 1
                if machine.instructions > 140_000_000 {
                    lateDelayReturns += 1
                    let registers = machine.cpu.registerSnapshot
                    if lateElapsed.count < 3 {
                        lateElapsed.append(registers.data[0])
                        print("Completed late delay: \(registers)")
                        #expect(registers.address[1...4] == [0x0211_A003, 0x0211_A002, 0x0211_A001, 0x0211_A000])
                        #expect(registers.data[0] >= registers.address[0])
                    }
                    if lateCallers.isEmpty {
                        var frame = registers.address[6]
                        for _ in 0..<5 {
                            guard (0x0400_0000..<0x07FF_FFF8).contains(frame) else { break }
                            lateCallers.append(try machine.bus.longRead(at: frame + 4))
                            frame = try machine.bus.longRead(at: frame)
                        }
                    }
                }
            }
            if trace.count == 16 { trace.removeFirst() }
            trace.append(pc)
            if pc == 0x0438_0000 { enteredLoader = true }
            if enteredLoader && (0x0400_0000..<0x0438_0000).contains(pc) { enteredLowRAM = true }
            if pc == 0x0438_1C68 {
                let sp = machine.cpu.registerSnapshot.address[7]
                let pointer = try machine.bus.longRead(at: sp &+ 4)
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
    print("Delay iterations=\(delayIterations), returns=\(delayReturns), late returns=\(lateDelayReturns), elapsed samples=\(lateElapsed), callers=\(lateCallers.map { String($0, radix: 16) })")
    print("Outer wait transitions [pending, target, LUN]=\(waitSamples)")
    // The guest must progress beyond its formerly persistent target-1 wait.
    #expect(waitSamples.contains([1, 1, 0]) && waitSamples.contains([1, 2, 0]) && waitSamples.contains([1, 3, 0]))
    #expect(delayIterations > delayReturns && lateDelayReturns > 1)
    #expect(lateElapsed.count == 3 && !lateCallers.isEmpty)
    #expect(enteredLoader && bootingSCSI && enteredLowRAM)
    // The final command must include both PERPENDICULAR MODE and its parameter.
    #expect(acceptedFIFO.count >= 2 && acceptedFIFO.suffix(2).first == 0x12)
    // Budget exhaustion is a bounded execution milestone, NOT verified OS boot.
    #expect(machine.instructions == 150_000_000 && !machine.cpu.isStopped)
}
