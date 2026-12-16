import Foundation

/// Opt-in experiment: redirect only the sd *block* strategy (bdevsw slot 6) to the PV driver,
/// in RAM. `_sdstrategy` stays intact, so raw devices such as /dev/rsd0a (fsck, labels)
/// keep using SCSI exactly as with the converter's bootstrap. The driver is placed in the
/// space of `_revarpinput` (532 bytes in both kernels): no kernel code or data refers to it,
/// and unlike startup code (which NeXTSTEP 3.3 reclaims at 0x400C000-0x401C000) its page is
/// never reused. Installation waits until `main` or later is running. No kernel or disk is written.
struct SSDKernelPatch {
    enum Failure: Error { case layout, loadedKernelMismatch }

    private let ready: [Range<Int>]
    private let donor: Range<Int>
    private let original: [UInt8]
    private let replacement: [UInt8]
    private let strategySlot: Int
    private let strategyAddress: Int
    private let driverAddress: Int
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
        let textBase = word(kernel, textCommand + 24)
        let text = textBase..<textBase + word(kernel, textCommand + 28)
        func function(_ name: String) throws -> Range<Int> {
            guard let start = symbols[name], text.contains(start),
                  let end = symbols.values.filter({ $0 > start }).min(), end <= text.upperBound else {
                throw Failure.layout
            }
            return start..<end
        }
        guard let strategy = symbols["_sdstrategy"], let bdevsw = symbols["_bdevsw"] else { throw Failure.layout }
        let donorFunction = try function("_revarpinput")
        ready = try ["_main", "_configure", "_setconf", "_vfs_mountroot"].map { name in
            let range = try function(name)
            return range.lowerBound - Int(NeXTBus.ramBase)..<range.upperBound - Int(NeXTBus.ramBase)
        }
        let fileOffset = word(kernel, textCommand + 32) + donorFunction.lowerBound - textBase
        original = Array(kernel[fileOffset..<fileOffset + donorFunction.count])
        donor = donorFunction.lowerBound - Int(NeXTBus.ramBase)..<donorFunction.upperBound - Int(NeXTBus.ramBase)
        strategySlot = bdevsw + 6 * 24 + 8 - Int(NeXTBus.ramBase)
        strategyAddress = strategy
        driverAddress = donorFunction.lowerBound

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
        let base = donorFunction.lowerBound
        for offset in [40, 64, 76, 176, 210, 258] { put(offset, base + oldState - oldBase) }
        for offset in [58, 138, 288] {
            put(offset, word(patched, codeOffset + offset) + oldBase - base)
        }
        // The driver's state word starts cleared, as in the converter's zero-filled __DATA.
        put(oldState - oldBase, 0)
        replacement = code
    }

    mutating func reset() { installed = false }

    mutating func installIfReady(pc: UInt32, supervisor: Bool, bus: inout NeXTBus) throws {
        let at = Int(pc) - Int(NeXTBus.ramBase)
        guard !installed, supervisor, ready.contains(where: { $0.contains(at) }) else { return }
        guard bus.pvBlock != nil, donor.lowerBound >= 0, donor.upperBound <= bus.ram.count,
              strategySlot >= 0, strategySlot + 4 <= bus.ram.count,
              bus.ram[donor].elementsEqual(original),
              bus.ram[strategySlot..<strategySlot + 4].reduce(0, { ($0 << 8) | Int($1) }) == strategyAddress else {
            throw Failure.loadedKernelMismatch
        }
        bus.ram.replaceSubrange(donor.lowerBound..<donor.lowerBound + replacement.count, with: replacement)
        let slot = UInt32(driverAddress)
        bus.ram.replaceSubrange(strategySlot..<strategySlot + 4,
                                with: (0..<4).map { UInt8(truncatingIfNeeded: slot >> (24 - $0 * 8)) })
        installed = true
    }
}
