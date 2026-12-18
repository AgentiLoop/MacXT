import Foundation
import Testing
@testable import GuestPatches

// StringTableFix (CLEANROOM_SPEC.md Part 6).

private let pattern: [UInt8] = [
    0x60, 0x10, 0x2F, 0x2E, 0xFF, 0xFC, 0x2F, 0x2E, 0xFF, 0xF8,
    0x61, 0xFF, 0x00, 0x02, 0x24, 0xC4, 0x50, 0x4F, 0x72, 0x3B,
]
private let fixed: [UInt8] = [
    0x60, 0x10, 0x2F, 0x2E, 0xFF, 0xFC, 0x61, 0xFF, 0xFF, 0xFF,
    0x0A, 0xA6, 0x2D, 0x40, 0xFF, 0xF8, 0x58, 0x4F, 0x72, 0x3B,
]

private func apply(_ bytes: inout [UInt8]) -> Int {
    bytes.withUnsafeMutableBytes { StringTableFix.apply(to: $0) }
}

@Test func fixKeepsTheFourOuterBytesAndCounts() {
    var bytes = [0x11, 0x22] + pattern + [0x33]
    #expect(apply(&bytes) == 1)
    #expect(bytes == [0x11, 0x22] + fixed + [0x33])
    // Fixed code is not the pattern any more.
    #expect(apply(&bytes) == 0)
    #expect(bytes == [0x11, 0x22] + fixed + [0x33])
}

@Test func copiesAreFoundOneAfterAnother() {
    var bytes = pattern + pattern + pattern
    #expect(apply(&bytes) == 3)
    #expect(bytes == fixed + fixed + fixed)
}

@Test func shortAndPartBuffersAreLeft() {
    var short = Array(pattern.dropLast())
    #expect(apply(&short) == 0 && short == Array(pattern.dropLast()))
    var empty: [UInt8] = []
    #expect(apply(&empty) == 0)
    // A copy cut off by the end of the buffer is not touched; the whole one before it is.
    var cut = pattern + Array(pattern.prefix(12))
    #expect(apply(&cut) == 1)
    #expect(cut == fixed + Array(pattern.prefix(12)))
}

@Test func dataAndBufferFormsAgree() {
    var bytes = [0x4E, 0x71] + pattern
    var data = Data(bytes)
    StringTableFix.apply(to: &data)
    #expect(apply(&bytes) == 1)
    #expect([UInt8](data) == bytes)
    // A slice of a larger Data is fixed in place too.
    var slice = Data([0, 0, 0] + pattern + [0])[3..<23]
    StringTableFix.apply(to: &slice)
    #expect([UInt8](slice) == fixed)
}
