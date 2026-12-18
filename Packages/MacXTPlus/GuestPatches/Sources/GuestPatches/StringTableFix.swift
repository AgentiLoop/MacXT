// OPENSTEP 4.2's System.framework reads a `"key";` line of a .strings file with
// strcpy(NULL, key) in -[NXStringTable readFromStream:]. The kernel answers that store with
// SIGBUS, so fbshow dies on Bootstrap.strings and the graphical boot panel never appears.
// As that code comes off a disk it is changed to value = NXCopyStringBuffer(key), which is what
// NEXTSTEP 3.3 gives such a line. Only the bytes read into the guest change; disks are untouched.
// From this module's CLEANROOM_SPEC.md, Part 6.
// Manual: none; the fix is MacXT's own ([compat]). The instructions are encoded as in the
//   M68000 Family Programmer's Reference Manual (BSR, MOVE, ADDQ); where they lie is a fact of
//   OPENSTEP 4.2's System.framework.

import Foundation

public enum StringTableFix {
    /// bra.b; move.l -4(a6),-(a7); move.l -8(a6),-(a7); bsr.l _strcpy; addq.w #8,a7; moveq #';',d1
    /// (System.framework B, -[NXStringTable readFromStream:] at $5086AEE).
    private static let original: [UInt8] = [
        0x60, 0x10, 0x2F, 0x2E, 0xFF, 0xFC, 0x2F, 0x2E, 0xFF, 0xF8,
        0x61, 0xFF, 0x00, 0x02, 0x24, 0xC4, 0x50, 0x4F, 0x72, 0x3B,
    ]
    /// move.l -4(a6),-(a7); bsr.l _NXCopyStringBuffer ($507759C); move.l d0,-8(a6); addq.w #4,a7
    private static let replacement: [UInt8] = [
        0x2F, 0x2E, 0xFF, 0xFC, 0x61, 0xFF, 0xFF, 0xFF, 0x0A, 0xA6,
        0x2D, 0x40, 0xFF, 0xF8, 0x58, 0x4F,
    ]
    private static let skip = 2

    /// Fixes every copy of the faulty sequence in `bytes`; answers how many were fixed.
    @discardableResult
    public static func apply(to bytes: UnsafeMutableRawBufferPointer) -> Int {
        guard let base = bytes.baseAddress, bytes.count >= original.count else { return 0 }
        var fixed = 0
        var cursor = 0
        while cursor + original.count <= bytes.count,
              let hit = memmem(base + cursor, bytes.count - cursor, original, original.count) {
            let at = base.distance(to: UnsafeMutableRawPointer(hit))
            replacement.withUnsafeBytes { (base + at + skip).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            fixed += 1
            cursor = at + original.count
        }
        return fixed
    }

    public static func apply(to data: inout Data) {
        data.withUnsafeMutableBytes { _ = apply(to: $0) }
    }
}
