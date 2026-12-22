// Larger-screen (1920 x 1080) support for the 68040 boards: video memory sizing,
// ROM display-description patch with CRC fix, early-globals move and kernel patches, written
// from MacXTMachine's CLEANROOM_SPEC.md (3.9) only. Moved out of the machine's ScreenSize.swift
// unchanged in behavior; MacXTMachine's NeXTBus calls it (LargerScreen.swift).
// Manual: none; a screen larger than NeXT's is MacXT's own ([compat]). The patterns searched
//   for are facts of NeXT's ROMs and kernels (MacXTMachine CLEANROOM_SPEC.md 3.9.2-3.9.4).

import Foundation

// MARK: - Small byte tools

/// Big-endian 32-bit image of an integer (low 32 bits kept).
private func be32(_ n: Int) -> [UInt8] {
    [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) }
}

/// "2A3C 0020" → [0x2A, 0x3C, 0x00, 0x20]; spaces are only for reading.
private func hex(_ text: String) -> [UInt8] {
    let digits = Array(text.filter { !$0.isWhitespace })
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16) ?? 0 }
}

/// Word-aligned positions where `needle` occurs inside `hay`, inspected in place.
private func wordAlignedHits(of needle: [UInt8], in hay: ArraySlice<UInt8>) -> [Int] {
    guard hay.count >= needle.count else { return [] }
    let first = hay.startIndex
    return stride(from: first, through: hay.endIndex - needle.count, by: 2).filter {
        hay[$0..<$0 + needle.count].elementsEqual(needle)
    }
}

/// Reflected CRC-32 (polynomial $EDB88320) as the ROM's self test computes it.
private struct ROMChecksum {
    private static let table: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { c, _ in c & 1 == 0 ? c >> 1 : (c >> 1) ^ 0xEDB8_8320 }
    }

    static func of<C: Collection>(_ bytes: C) -> [UInt8] where C.Element == UInt8 {
        let sum = bytes.reduce(UInt32.max) { crc, byte in
            (crc >> 8) ^ table[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        return be32(Int(~sum))
    }
}

/// One edit: wherever `pattern` appears, `replacement` goes `skip` bytes into it.
private struct Patch {
    let pattern: [UInt8]
    let skip: Int
    let replacement: [UInt8]

    init(_ pattern: String, _ skip: Int, _ replacement: [UInt8]) {
        (self.pattern, self.skip, self.replacement) = (hex(pattern), skip, replacement)
    }
}

// MARK: - Video memory layout

/// A screen's size in pixels.
private struct Area {
    let width: Int
    let height: Int
}

private struct Layout {
    let screen: Area
    let turbo: Bool

    func lineBytes(color: Bool) -> Int { color ? screen.width << 1 : screen.width >> 2 }
    var tailRows: Int { turbo ? 104 : 78 }
    var monoReserve: Int { turbo ? 0x800 : 0x5800 }
    var cursorLongs: Int { screen.width / 16 }
}

// MARK: - ROM display description

/// A place in the ROM where one pixel format's display description is filled in.
private struct DescriptionSite {
    let twoPixelsPerWord: Bool
    let hook: Int
    let returnAt: Int

    private static let widthStore = hex("217C 0000 0460 032C")
    private static let tailCopy = hex("1168 0009 034C")
    private static let lookahead = 0x300

    static func all(in rom: [UInt8]) -> [DescriptionSite] {
        stride(from: 0, to: rom.count - 6, by: 2).compactMap { site(at: $0, in: rom) }
    }

    private static func site(at p: Int, in rom: [UInt8]) -> DescriptionSite? {
        let opcode = rom[p], count = rom[p + 1]
        let register = (opcode >> 1) & 7
        guard opcode & 0xF1 == 0x70, count == 2 || count == 16,
              rom[p + 2...p + 5].elementsEqual([0x21, 0x40 | register, 0x03, 0x24]) else { return nil }
        let limit = min(p + lookahead, rom.count - 2)
        guard let rts = stride(from: p, to: limit, by: 2).first(where: { rom[$0] == 0x4E && rom[$0 + 1] == 0x75 })
        else { return nil }
        let body = rom[p..<rts]
        guard !wordAlignedHits(of: widthStore, in: body).isEmpty,
              let hook = wordAlignedHits(of: tailCopy, in: body).first else { return nil }
        return DescriptionSite(twoPixelsPerWord: count == 2, hook: hook, returnAt: rts)
    }

    func trampoline(for layout: Layout, original rom: [UInt8]) -> [UInt8] {
        let line = layout.lineBytes(color: twoPixelsPerWord)
        let start: Int
        switch (layout.turbo, twoPixelsPerWord) {
        case (true, _): start = 0x0C00_0000
        case (false, true): start = 0x2C00_0000
        case (false, false): start = HDScreen.videoBase
        }
        let picture = line * layout.screen.height
        let fields: KeyValuePairs<Int, Int> = [
            0x328: line, 0x32C: layout.screen.width, 0x330: layout.screen.width, 0x334: layout.screen.height,
            0x36C: picture, 0x370: start + picture, 0x374: start + picture, 0x378: line * layout.tailRows,
        ]
        let stores: [UInt8] = fields.flatMap { (offset: Int, value: Int) -> [UInt8] in
            [0x21, 0x7C] + be32(value) + [UInt8(offset >> 8), UInt8(offset & 0xFF)]
        }
        return stores + rom[hook...returnAt + 1]
    }
}

/// Hands out zero-filled ROM space from $1F000 upward.
private struct SpareROM {
    static let origin = 0x1_F000
    private(set) var next = origin

    var used: Bool { next > Self.origin }

    mutating func claim(_ code: [UInt8], in rom: inout [UInt8]) throws -> Int {
        let range = next..<next + code.count
        guard range.upperBound <= rom.count, rom[range].allSatisfy({ $0 == 0 }) else {
            throw HDScreen.Unsupported()
        }
        rom.replaceSubrange(range, with: code)
        next = range.upperBound
        return range.lowerBound
    }
}

// MARK: - Kernel patch tables

private enum KernelPatches {
    /// What the edits below look for, which does not depend on the screen's size.
    static let turboSieve = PatternSieve(turbo(anyLayout, color: true, videoBytes: 0).map(\.pattern))
    static let classicSieve = PatternSieve(classic(anyLayout).map(\.pattern))
    private static let anyLayout = Layout(screen: Area(width: 1920, height: 1080), turbo: false)

    /// Both board paths use the custom row length. Full-width loads also hold 128
    /// longs (2048 pixels), which a signed MOVEQ immediate cannot represent.
    static func pointerRows(_ longs: Int) -> [Patch] {
        let load = hex("2A3C") + be32(longs)
        return [
            Patch("7A46 2D45 FFF8 BC79 040C 4358 6606 7A48 2D45 FFF8", 0,
                  load + hex("2D45 FFF8 4E71 4E71 4E71 4E71 4E71")),
            Patch("7A46 2D45 FFFC 3A09 BA79 040C 4358 6606 7A48 2D45 FFFC", 0,
                  load + hex("2D45 FFFC 4E71 4E71 4E71 4E71 4E71 4E71")),
            Patch("7A46 2D45 FFF8 0C46 0139 6606 7A48 2D45 FFF8", 0,
                  load + hex("2D45 FFF8 4E71 4E71 4E71 4E71")),
            Patch("7E46 3A3C 0139 BA4A 6602 7E48", 0,
                  hex("2E3C") + be32(longs) + hex("3A3C 0139 4E71")),
        ]
    }

    static func turbo(_ layout: Layout, color: Bool, videoBytes: Int) -> [Patch] {
        var list = [
            Patch("2A3C 0020 0000 9AA9 0048", 2, be32(videoBytes)),
            Patch("203C 0000 03A8 0C79 0139", 2, be32(layout.screen.height + layout.tailRows)),
        ]
        if color {
            let leftover = videoBytes - layout.lineBytes(color: true) * layout.screen.height
            list.append(Patch("7A20 4845 9AAA 0048 2545 0054", 0, hex("257C") + be32(leftover) + hex("0054 4E71 4E71")))
        }
        list += pointerRows(layout.cursorLongs)
        return list
    }

    /// The non-turbo kernels: NeXTSTEP 3.3 and OPENSTEP 4.2 code the same description with
    /// different registers, so each row below lists both spellings.
    static func classic(_ layout: Layout) -> [Patch] {
        let w = be32(layout.screen.width), h = be32(layout.screen.height)
        let line = layout.lineBytes(color: true)
        let picture = be32(line * layout.screen.height)
        let tail = be32(line * layout.tailRows)
        let rows = be32(layout.screen.height + layout.tailRows)

        typealias Twin = (nextstep: String, openstep: String, skip: Int, value: [UInt8], openstepValue: [UInt8]?)
        let twins: [Twin] = [
            ("263C 0000 0460 243C 0000 0480 283C 0000 0340", "243C 0000 0460 223C 0000 0480 263C 0000 0340", 0,
             hex("263C") + w + hex("243C") + w + hex("283C") + h, hex("243C") + w + hex("223C") + w + hex("263C") + h),
            ("6606 203C 0000 038E 9084", "6606 203C 0000 038E 9083", 4, rows, nil),
            ("6606 203C 0000 0900 2140 0004", "6606 203C 0000 0900 2340 0004", 4, be32(line), nil),
            ("217C 0000 0460 0008", "237C 0000 0460 0008", 2, w, nil),
            ("6606 203C 0000 0480 2140 000C", "6606 203C 0000 0480 2340 000C", 4, w, nil),
            ("217C 0000 0340 0010", "237C 0000 0340 0010", 2, h, nil),
            ("6606 203C 001D 4000 2140 0048", "6606 203C 001D 4000 2340 0048", 4, picture, nil),
            ("6608 0080 001D 4000 6006", "6608 0680 001D 4000 6006", 4, picture, nil),
            ("660C 2240 43F1 0E00 2009 E180 6008", "307C 004E 660A 41F0 8E00 2008 E180 600C", 0,
             hex("203C") + tail + hex("600E"), hex("203C") + tail + hex("6014")),
        ]
        var list = twins.map { Patch($0.nextstep, $0.skip, $0.value) }
            + twins.map { Patch($0.openstep, $0.skip, $0.openstepValue ?? $0.value) }
        list += pointerRows(layout.cursorLongs)
        return list
    }
}

// MARK: - Entry points

public enum HDScreen {
    /// The ROM has no display description this patch knows, or no spare space for it.
    public struct Unsupported: Error {}

    /// Where the CPU board's video memory starts on the non-turbo boards (NeXTBus.videoBase).
    public static let videoBase = 0x0B00_0000

    public static func videoMemoryBytes(width: Int, height: Int, color: Bool, turbo: Bool) -> Int {
        let layout = Layout(screen: Area(width: width, height: height), turbo: turbo)
        let need = layout.lineBytes(color: color) * (height + layout.tailRows) + (color ? 0 : layout.monoReserve)
        var size = 1
        while size < need { size <<= 1 }
        return width == 2048 && height == 1280 ? size << 1 : size
    }

    public static func describing(width: Int, height: Int, rom image: [UInt8], turbo: Bool, color: Bool) throws -> [UInt8] {
        let layout = Layout(screen: Area(width: width, height: height), turbo: turbo)
        var patched = color
            ? image
            : movingEarlyGlobals(in: image, to: videoMemoryBytes(width: width, height: height, color: false, turbo: turbo))
        var spare = SpareROM()
        for site in DescriptionSite.all(in: image) {
            let landing = try spare.claim(site.trampoline(for: layout, original: image), in: &patched)
            patched.replaceSubrange(site.hook..<site.hook + 6, with: [0x4E, 0xF9] + be32(0x0100_0000 + landing))
        }
        guard spare.used else { throw Unsupported() }
        let stamp = 26..<30
        if image[stamp].elementsEqual(ROMChecksum.of(image[30...])) {
            patched.replaceSubrange(stamp, with: ROMChecksum.of(patched[30...]))
        }
        return patched
    }

    public static func movingEarlyGlobals(in image: [UInt8], to videoBytes: Int) -> [UInt8] {
        let growth = videoBytes - 0x4_0000
        let addresses: [(String, Int)] = [
            ("DFFC 0003 F800", 2), ("0684 0003 FE00", 2), ("0680 0004 0000 2740 00E8", 2),
            ("4FF5 0170 0B03 F800", 4), ("2A3C 0B03 A800 4AAE 0010", 2),
            ("277C 0B03 AC00 00E8", 2), ("277C 0B03 AC00 00EC", 2),
        ]
        var copy = image
        for (text, skip) in addresses {
            for hit in wordAlignedHits(of: hex(text), in: image[...]) {
                let spot = hit + skip..<hit + skip + 4
                let old = image[spot].reduce(0) { ($0 << 8) | Int($1) }
                copy.replaceSubrange(spot, with: be32(old + growth))
            }
        }
        return copy
    }

    /// The loaded kernel's screen description, every occurrence in the low 2 MiB of `ram`
    /// (or only in `ranges` of it: a match that crosses a range's edge is still found).
    /// Answers whether anything in memory was changed (a patch already in place is not a change).
    @discardableResult
    public static func extendKernel(ram: inout [UInt8], width: Int, height: Int, color: Bool, turbo: Bool, videoBytes: Int,
                                    ranges: [Range<Int>] = [0..<0x20_0000]) -> Bool {
        // Mostly there is nothing to change, and one pass for all the patterns says so. Only
        // after a hit does each edit go over memory in its turn, as one may bear on the next.
        let sieve = turbo ? KernelPatches.turboSieve : KernelPatches.classicSieve
        let reach = sieve.patterns.map(\.count).max()! - 1
        let window = min(ram.count, 0x20_0000)
        let any = ram.withUnsafeBytes { all in
            ranges.contains { range in
                let from = max(0, range.lowerBound - reach), to = min(window, range.upperBound + reach)
                return from < to && sieve.finds(in: UnsafeRawBufferPointer(rebasing: all[from..<to]))
            }
        }
        guard any else { return false }
        let layout = Layout(screen: Area(width: width, height: height), turbo: turbo)
        let edits = turbo
            ? KernelPatches.turbo(layout, color: color, videoBytes: videoBytes)
            : KernelPatches.classic(layout)
        var changed = false
        for edit in edits where apply(edit, to: &ram, within: ranges) { changed = true }
        return changed
    }

    private static func apply(_ patch: Patch, to ram: inout [UInt8], within ranges: [Range<Int>]) -> Bool {
        var changed = false
        let window = min(ram.count, 0x20_0000)
        let reach = patch.pattern.count - 1
        for range in ranges {
            var cursor = max(0, range.lowerBound - reach)
            let end = min(window, range.upperBound + reach)
            while cursor < end, let hit = search(patch.pattern, in: ram, from: cursor, below: end) {
                let at = hit + patch.skip
                if !ram[at..<at + patch.replacement.count].elementsEqual(patch.replacement) { changed = true }
                ram.replaceSubrange(at..<at + patch.replacement.count, with: patch.replacement)
                cursor = hit + patch.pattern.count
            }
        }
        return changed
    }

    private static func search(_ needle: [UInt8], in ram: [UInt8], from start: Int, below end: Int) -> Int? {
        ram.withUnsafeBytes { buffer -> Int? in
            guard let origin = buffer.baseAddress,
                  let found = memmem(origin + start, end - start, needle, needle.count) else { return nil }
            return origin.distance(to: UnsafeRawPointer(found))
        }
    }
}
