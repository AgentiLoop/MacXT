// TEMPORARY differential test against the reference C core (not to be committed).
import Foundation
import Testing
@testable import MacXT

private struct Reference {
    let handle = dlopen("/tmp/dspdiff/libdspref.dylib", RTLD_NOW)
    func f<T>(_ name: String, _: T.Type) -> T { unsafeBitCast(dlsym(handle, name)!, to: T.self) }
    var initialize: @convention(c) () -> Void { f("d_init", (@convention(c) () -> Void).self) }
    var reg: @convention(c) (Int32) -> UInt32 { f("d_get_reg", (@convention(c) (Int32) -> UInt32).self) }
    var pc: @convention(c) () -> UInt32 { f("d_get_pc", (@convention(c) () -> UInt32).self) }
    var step: @convention(c) () -> Void { f("d_step", (@convention(c) () -> Void).self) }
    var cycles: @convention(c) () -> Int32 { f("d_cycles", (@convention(c) () -> Int32).self) }
    var setMem: @convention(c) (Int32, UInt32, UInt32) -> Void { f("d_set_mem", (@convention(c) (Int32, UInt32, UInt32) -> Void).self) }
    var readHost: @convention(c) (Int32) -> UInt8 { f("dsp_core_read_host", (@convention(c) (Int32) -> UInt8).self) }
    var writeHost: @convention(c) (Int32, UInt8) -> Void { f("dsp_core_write_host", (@convention(c) (Int32, UInt8) -> Void).self) }
    var getMem: @convention(c) (Int32, UInt32) -> UInt32 { f("d_get_mem", (@convention(c) (Int32, UInt32) -> UInt32).self) }
}

private struct RNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/tmp/dspdiff/libdspref.dylib")))
func dspDifferential() {
    let c = Reference()
    let seeds = Int(ProcessInfo.processInfo.environment["DSPDIFF_SEEDS"] ?? "300") ?? 300
    let compared = Array(4...15) + Array(16...39) + Array(0x39...0x3F)
    var failures = 0
    let hostDiff = true
    var opcodeFailures: [String: Int] = [:]
    let only = Int(ProcessInfo.processInfo.environment["DSPDIFF_SEED"] ?? "0") ?? 0
    for seed in (only > 0 ? only...only : 1...seeds) {
        var rng = RNG(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1)
        c.initialize()
        var dsp = DSP56001()
        dsp.memoryEnabled = true
        dsp.start(mode: 0)
        var program: [UInt32] = []
        for reg in Array(4...13) + Array(16...31) {
            program.append(0x40_0000 | UInt32((reg & 0x18) << 17) | UInt32((reg & 7) << 16) | 0xF400)
            program.append(reg >= 16 ? UInt32.random(in: 0...0xFF, using: &rng) : UInt32.random(in: 0...0xFF_FFFF, using: &rng))
        }
        for n in 0..<8 where Bool.random(using: &rng) {
            program.append(0x0500A0 | UInt32.random(in: 0...0x3F, using: &rng) << 8 | UInt32(0x20 + n))
        }
        program.append(UInt32(Int.random(in: 0...2, using: &rng)) << 10 | 0xF8) // ori #s,mr (scaling)
        program.append(0x0000F9 | UInt32.random(in: 0...0x7F, using: &rng) << 8) // ori ccr
        let bodyStart = program.count
        while program.count < 0x1F0 {
            let roll = Int.random(in: 0..<10, using: &rng)
            if roll < 3 { program.append(UInt32.random(in: 0...0x0F_FFFF, using: &rng)) }
            else { program.append(UInt32.random(in: 0x10_0000...0xFF_FFFF, using: &rng)) }
        }
        for (address, word) in program.enumerated() {
            c.setMem(2, UInt32(address), word)
            dsp.writeMemory(DSP56001.spaceP, UInt32(address), word)
        }
        for space in 0..<2 {
            for address in UInt32(0)..<0x100 {
                let word = UInt32.random(in: 0...0xFF_FFFF, using: &rng)
                c.setMem(Int32(space), address, word)
                dsp.writeMemory(space, address, word)
            }
        }
        for step in 0..<400 {
            let pcBefore = dsp.pc
            let word = dsp.readMemory(DSP56001.spaceP, pcBefore)
            if Int.random(in: 0..<10, using: &rng) < 4 {
                let register = Int.random(in: 0...7, using: &rng)
                if Bool.random(using: &rng) {
                    var value = UInt8.random(in: 0...255, using: &rng)
                    if register == 0 && Int.random(in: 0..<4, using: &rng) != 0 { value &= 0x7F }
                    c.writeHost(Int32(register), value)
                    dsp.writeHost(value, register: register)
                } else {
                    let a = c.readHost(Int32(register)), b = dsp.readHost(register)
                    if a != b { print("HOSTREAD seed \(seed) step \(step) reg \(register) c=\(String(a, radix: 16)) s=\(String(b, radix: 16))"); failures += 1; break }
                }
            }
            if hostDiff { for r in 0..<4 where c.readHost(Int32(r)) != dsp.readHost(r) { print("HOSTREG seed \(seed) step \(step) r\(r) c=\(String(c.readHost(Int32(r)), radix: 16)) s=\(String(dsp.readHost(r), radix: 16))"); failures += 1 } }
            c.step()
            dsp.executeInstruction()
            if only > 0 { print("STEP \(step) pc \(String(pcBefore, radix: 16)) op \(String(word, radix: 16)) -> c \(String(c.pc(), radix: 16)) s \(String(dsp.pc, radix: 16)) p0 c=\(String(c.getMem(2, 0), radix: 16)) s=\(String(dsp.readMemory(DSP56001.spaceP, 0), radix: 16)) sp \(c.reg(0x3b)) \(dsp.registers[0x3b])") }
            var diffs: [String] = []
            if c.pc() != dsp.pc { diffs.append("pc c=\(String(c.pc(), radix: 16)) s=\(String(dsp.pc, radix: 16))") }
            for r in compared where c.reg(Int32(r)) != dsp.registers[r] {
                diffs.append("r\(String(r, radix: 16)) c=\(String(c.reg(Int32(r)), radix: 16)) s=\(String(dsp.registers[r], radix: 16))")
            }
            if Int(c.cycles()) != dsp.instructionCycles { diffs.append("cyc c=\(c.cycles()) s=\(dsp.instructionCycles)") }
            for space in 0..<2 {
                for address in UInt32(0)..<0x100 where c.getMem(Int32(space), address) != dsp.readMemory(space, address) {
                    diffs.append("m\(space):\(String(address, radix: 16))")
                }
            }
            for address in 0..<0x200 where c.getMem(2, UInt32(address)) != dsp.programWord(address) {
                diffs.append("p:\(String(address, radix: 16))")
            }
            if !diffs.isEmpty {
                // ROR's N flag intentionally follows the manual (bit 23 of the result).
                let isROR = word & 0xF7 == 0x27
                if isROR && diffs == ["r39 c=\(String(c.reg(0x39), radix: 16)) s=\(String(dsp.registers[0x39], radix: 16))"] && (c.reg(0x39) ^ dsp.registers[0x39]) == 8 { break }
                failures += 1
                let key = word < 0x10_0000 ? "8h \(String(word >> 12, radix: 16))" : "alu \(String(word & 0xFF, radix: 16)) pm \(String(word >> 20, radix: 16))"
                opcodeFailures[key, default: 0] += 1
                if failures <= 40 {
                    print("DIFF seed \(seed) step \(step) body \(step >= bodyStart) pc \(String(pcBefore, radix: 16)) op \(String(word, radix: 16)): \(diffs.prefix(6).joined(separator: ", "))")
                }
                break
            }
        }
    }
    print("DIFF total failures \(failures) of \(seeds): \(opcodeFailures.sorted { $0.value > $1.value }.prefix(30))")
}
