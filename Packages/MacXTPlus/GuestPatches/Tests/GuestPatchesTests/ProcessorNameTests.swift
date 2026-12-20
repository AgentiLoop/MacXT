import Testing
@testable import GuestPatches

@Test func processorNameFindsBothTablesAnywhereInRAM() {
    var ram = [UInt8](repeating: 0, count: 0x40_0000)
    let slotNames = Array("MC680x0\u{0}68030\u{0}68040\u{0}VAX".utf8)
    let archNames = Array("Motorola 68040\u{0}\u{0}Motorola 68030".utf8)
    ram.replaceSubrange(0x3F_0010..<0x3F_0010 + slotNames.count, with: slotNames)
    ram.replaceSubrange(0x12_3456..<0x12_3456 + archNames.count, with: archNames)
    let digits = ram.withUnsafeBytes { ProcessorName.digits(in: $0) }
    #expect(Set(digits) == [0x3F_0010 + 17, 0x12_3456 + 12])
    for offset in digits { ram[offset] = ProcessorName.replacement }
    #expect(String(decoding: ram[0x3F_0010 + 14..<0x3F_0010 + 19], as: UTF8.self) == "68060")
    #expect(String(decoding: ram[0x12_3456 + 9..<0x12_3456 + 14], as: UTF8.self) == "68060")
    // Done once: the changed tables no longer match, and the 68030 names are untouched.
    #expect(ram.withUnsafeBytes { ProcessorName.digits(in: $0) }.isEmpty)
}
