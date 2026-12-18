// The PV SSD kernel: a supported NeXTSTEP 3.3 or OPENSTEP 4.2 kernel whose sd block strategy
// (bdevsw slot 6) goes to the PV disk. Used by the SSD converter (a bootstrap disk with this
// kernel) and by SSDKernelPatch (the same driver put into a loaded kernel in RAM).
// From this module's CLEANROOM_SPEC.md, Part 7.
// Manual: none for the patch, which is MacXT's own ([compat]). The file layout is NeXT's
//   <mach-o/loader.h> and <mach-o/nlist.h>; struct buf and the block device switch are BSD's
//   <sys/buf.h> and <sys/conf.h>; the device the driver talks to is ../PVBlock/CLEANROOM_SPEC.md.

import CryptoKit
import Foundation

public enum PVKernel {
    public struct Failure: Error, LocalizedError {
        public let message: String
        init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // Native m68k code compiled from Guest/PVBlock/root.c. Kernel addresses are
    // relocated below; no NeXT kernel bytes are distributed with the application.
    static let strategy = Data(base64Encoded:
        "TlYAAEjnPiAkbgAIJioAFCoqACAgKgAk0IAoAAaEAAABQCVDAChKuQAAAS5mHEh4AEAvPEAAAABh/////8YjwAAAAS5QT2cAAMogeQAAAS4gEAyATVhCRGYAALhKqgAkbQAAsOjDBclmAACoIBICgAQAABB8ELyAZwAAmEqDZ3YvBS85AAAAAGH/////diQAUE9nfujCBclmeAKAAAAf/yI8AAAgAJKAtoFkAiIDIHkAAAEuIUQAGCFCABwhQQAgcAIIKgAAAANnAnABIUAAJCB5AAABLiAoAChmNiAoACyygGYuloHagSABfAnsqNiAJUMAKGaKMCoAAgJAAQFmHCB5AAABLnwDIUYAJCAoAChnCjV8AAUAHHwEjZIvCmH////+4EzuBHz/6E5eTnU=")!

    public static func patched(_ original: Data) throws -> Data {
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        let supported = [
            "f1c68dcb7e99e71c7ada5b1ca733b238b90ed337e8fb9512161e2a7120090ddb", // NeXTSTEP 3.3
            "9330f78076fe5074a04914369aa9d0923e6115c979f5b0144f18a7b0e71fb3a3", // OPENSTEP 4.2
        ]
        guard supported.contains(hash) else {
            throw Failure("This kernel is not supported by the SSD converter. The original HD has not been changed.")
        }
        func word(_ data: Data, _ offset: Int) -> Int {
            data[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        }
        func put(_ data: inout Data, _ offset: Int, _ value: Int) {
            let v = UInt32(truncatingIfNeeded: value)
            for n in 0..<4 { data[offset + n] = UInt8(truncatingIfNeeded: v >> (24 - n * 8)) }
        }
        // The hash gate above makes these Mach-O offsets and relocations exact,
        // rather than an optimistic parser for arbitrary guest executables.
        var commands: [(kind: Int, offset: Int)] = []
        var at = 28
        for _ in 0..<word(original, 16) {
            commands.append((word(original, at), at))
            at += word(original, at + 4)
        }
        let segments = commands.filter { $0.kind == 1 }
        guard let dataCommand = segments.first(where: {
            original[$0.offset + 8..<$0.offset + 14] == Data("__DATA".utf8)
        })?.offset, let symbolsCommand = commands.first(where: { $0.kind == 2 })?.offset else {
            throw Failure("The kernel has no data segment or symbol table.")
        }
        let base = segments.map { word(original, $0.offset + 24) + word(original, $0.offset + 28) }.max()!
        let symbolOffset = word(original, symbolsCommand + 8)
        let stringOffset = word(original, symbolsCommand + 16)
        var symbols: [String: Int] = [:]
        for i in 0..<word(original, symbolsCommand + 12) {
            let record = symbolOffset + i * 12
            guard original[record + 4] & 0x0e == 0x0e else { continue }
            let start = stringOffset + word(original, record)
            let end = original[start...].firstIndex(of: 0)!
            symbols[String(decoding: original[start..<end], as: UTF8.self)] = word(original, record + 8)
        }
        func symbol(_ name: String) throws -> Int {
            guard let value = symbols[name] else { throw Failure("Kernel symbol missing: \(name)") }
            return value
        }
        let bss = (base + strategy.count + 3) & ~3
        var code = strategy
        for offset in [40, 64, 76, 176, 210, 258] { put(&code, offset, bss) }
        put(&code, 132, try symbol("_kernel_pmap"))
        for (offset, name) in [(58, "_map_addr"), (138, "_pmap_extract"), (288, "_biodone")] {
            put(&code, offset, try symbol(name) - base - offset)
        }
        let vm = word(original, dataCommand + 24)
        let fileOffset = word(original, dataCommand + 32)
        let fileSize = word(original, dataCommand + 36)
        let newSize = bss + 4 - vm
        let extra = newSize - fileSize
        let insert = fileOffset + fileSize
        let entry = fileOffset + (try symbol("_bdevsw")) - vm + 6 * 24 + 8
        guard word(original, entry) == (try symbol("_sdstrategy")), extra > 0 else {
            throw Failure("The kernel disk strategy does not match the supported layout.")
        }
        var result = original
        result.insert(contentsOf: repeatElement(UInt8(0), count: extra), at: insert)
        for field in [8, 16] { put(&result, symbolsCommand + field, word(original, symbolsCommand + field) + extra) }
        put(&result, dataCommand + 28, newSize)
        put(&result, dataCommand + 36, newSize)
        result.replaceSubrange(fileOffset + base - vm..<fileOffset + base - vm + code.count, with: code)
        put(&result, entry, base)
        return result
    }
}
