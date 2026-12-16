import Foundation

/// Opt-in experiment: replace the existing disk strategy in RAM, reusing its space.
/// The source kernel is hash-checked by the converter; no kernel or disk is written.
struct SSDKernelPatch {
    enum Failure: Error { case layout, loadedKernelMismatch }

    private let text: Range<Int>
    private let function: Range<Int>
    private let original: [UInt8]
    private let replacement: [UInt8]
    private let strategySlot: Int
    private let strategyAddress: Int
    private(set) var installed = false

    init(kernel: Data) throws {
        let patched = try SSDConverter.patchedKernel(kernel)
        func word(_ data: Data, _ offset: Int) -> Int {
            data[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        }
        var at = 28
        var textCommand = 0, dataCommand = 0, symbolsCommand = 0
        for _ in 0..<word(kernel, 16) {
            if word(kernel, at) == 1 {
                let name = String(decoding: kernel[at + 8..<at + 24].prefix { $0 != 0 }, as: UTF8.self)
                if name == "__TEXT" { textCommand = at }
                if name == "__DATA" { dataCommand = at }
            }
            if word(kernel, at) == 2 { symbolsCommand = at }
            at += word(kernel, at + 4)
        }
        guard textCommand != 0, dataCommand != 0, symbolsCommand != 0 else { throw Failure.layout }
        var symbols: [String: Int] = [:]
        for i in 0..<word(kernel, symbolsCommand + 12) {
            let record = word(kernel, symbolsCommand + 8) + i * 12
            guard kernel[record + 4] & 0x0e == 0x0e else { continue }
            let start = word(kernel, symbolsCommand + 16) + word(kernel, record)
            let name = String(decoding: kernel[start...].prefix { $0 != 0 }, as: UTF8.self)
            symbols[name] = word(kernel, record + 8)
        }
        guard let strategy = symbols["_sdstrategy"], let bdevsw = symbols["_bdevsw"],
              let end = symbols.values.filter({ $0 > strategy }).min() else { throw Failure.layout }
        let textBase = word(kernel, textCommand + 24)
        text = textBase..<textBase + word(kernel, textCommand + 28)
        guard text.contains(strategy), end <= text.upperBound else { throw Failure.layout }
        let fileOffset = word(kernel, textCommand + 32) + strategy - textBase
        original = Array(kernel[fileOffset..<fileOffset + end - strategy])
        function = strategy - Int(NeXTBus.ramBase)..<end - Int(NeXTBus.ramBase)
        strategySlot = bdevsw + 6 * 24 + 8 - Int(NeXTBus.ramBase)
        strategyAddress = strategy

        let dataBase = word(kernel, dataCommand + 24)
        let dataOffset = word(kernel, dataCommand + 32)
        let slotOffset = dataOffset + bdevsw + 6 * 24 + 8 - dataBase
        let oldBase = word(patched, slotOffset)
        let codeOffset = dataOffset + oldBase - dataBase
        let oldState = word(patched, codeOffset + 40)
        var code = Array(patched[codeOffset..<codeOffset + oldState + 4 - oldBase])
        guard code.count <= original.count else { throw Failure.layout }
        func put(_ offset: Int, _ value: Int) {
            let v = UInt32(truncatingIfNeeded: value)
            for n in 0..<4 { code[offset + n] = UInt8(truncatingIfNeeded: v >> (24 - n * 8)) }
        }
        for offset in [40, 64, 76, 176, 210, 258] { put(offset, strategy + oldState - oldBase) }
        for offset in [58, 138, 288] {
            put(offset, word(patched, codeOffset + offset) + oldBase - strategy)
        }
        replacement = code
    }

    mutating func reset() { installed = false }

    mutating func installIfReady(pc: UInt32, supervisor: Bool, bus: inout NeXTBus) throws {
        guard !installed, supervisor, text.contains(Int(pc)) else { return }
        guard bus.pvBlock != nil, function.lowerBound >= 0, function.upperBound <= bus.ram.count,
              strategySlot >= 0, strategySlot + 4 <= bus.ram.count,
              bus.ram[function].elementsEqual(original),
              bus.ram[strategySlot..<strategySlot + 4].reduce(0, { ($0 << 8) | Int($1) }) == strategyAddress else {
            throw Failure.loadedKernelMismatch
        }
        bus.ram.replaceSubrange(function.lowerBound..<function.lowerBound + replacement.count, with: replacement)
        installed = true
    }
}
