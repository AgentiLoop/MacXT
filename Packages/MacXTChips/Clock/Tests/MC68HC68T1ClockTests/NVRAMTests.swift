import Testing
import MC68HC68T1Clock

/// What the two ROMs were measured to write to a blank chip (CLEANROOM_SPEC.md, 5.1): the
/// NeXTcube, the NeXTstation Color, and both turbo boards.
private let romImages: [(memoryCode: UInt16, bytes: [UInt8])] = [
    (0xFB6D, [0x94, 0x0F, 0x40, 0, 0, 0, 0, 0, 0, 0, 0xFB, 0x6D, 0, 0, 0x11, 0, 0, 0, 0x65, 0x6E,
              0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xBA, 0x13]),
    (0xF249, [0x94, 0x0F, 0x40, 0, 0, 0, 0, 0, 0, 0, 0xF2, 0x49, 0, 0, 0x11, 0, 0, 0, 0x65, 0x6E,
              0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xC3, 0x37]),
    (0x0249, [0x94, 0x0F, 0x40, 0, 0, 0, 0, 0, 0, 0, 0x02, 0x49, 0, 0, 0x11, 0, 0, 0, 0x65, 0x6E,
              0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xB3, 0x38]),
]

private func sum(_ bytes: [UInt8]) -> Int {
    var total = stride(from: 0, to: 32, by: 2).reduce(0) { $0 + Int(bytes[$1]) << 8 + Int(bytes[$1 + 1]) }
    while total > 0xFFFF { total = (total & 0xFFFF) + (total >> 16) }
    return total
}

@Test func blankChipHasBlankRAM() {
    let chip = RTCSerial()
    #expect(chip.clockRAM == [UInt8](repeating: 0, count: 32))
    #expect(!chip.verboseBoot && chip.bootCommand.isEmpty)
}

@Test func startImageIsTheROMsButForThreeChoices() {
    for (code, rom) in romImages {
        let ours = RTCSerial(memoryCode: code).clockRAM
        #expect(ours.count == 32 && sum(ours) == 0xFFFF)
        // The boot command, the tests at power-on and the checksum over them: nothing else.
        for index in 0..<30 where ![14, 18, 19].contains(index) { #expect(ours[index] == rom[index]) }
        #expect(rom[14] == 0x11 && ours[14] == 0x09)
        #expect(Array(rom[18..<20]) == Array("en".utf8) && Array(ours[18..<20]) == Array("sd".utf8))
    }
}

@Test func checksumIsTheOneTheROMWrites() {
    for (code, rom) in romImages {
        #expect(sum(rom) == 0xFFFF)
        var chip = RTCSerial(memoryCode: code)
        var bytes = rom
        bytes[30] = 0; bytes[31] = 0
        chip.clockRAM = bytes
        chip.bootDrive = "en"
        #expect(chip.clockRAM == rom)
    }
}

@Test func bootSettingsChangeTheirFieldAndTheChecksumOnly() {
    var chip = RTCSerial(memoryCode: 0xFB6D)
    let start = chip.clockRAM
    #expect(chip.verboseBoot && chip.bootDrive == "sd" && chip.bootCommand == "sd")

    chip.verboseBoot = false
    #expect(!chip.verboseBoot && chip.clockRAM[14] == 0x01 && sum(chip.clockRAM) == 0xFFFF)
    for index in 0..<30 where index != 14 { #expect(chip.clockRAM[index] == start[index]) }
    chip.verboseBoot = true
    #expect(chip.clockRAM == start)

    chip.bootDrive = "fd"
    #expect(chip.bootDrive == "fd" && chip.bootCommand == "fd" && sum(chip.clockRAM) == 0xFFFF)
    for index in 0..<30 where index != 18 && index != 19 { #expect(chip.clockRAM[index] == start[index]) }

    chip.bootCommand = "sd -s"
    #expect(Array(chip.clockRAM[18..<30]) == Array("sd -s".utf8) + [UInt8](repeating: 0, count: 7))
    #expect(chip.bootCommand == "sd -s" && chip.bootDrive == "sd" && sum(chip.clockRAM) == 0xFFFF)
    chip.bootCommand = "sd abcdefgh"
    #expect(chip.bootCommand == "sd abcdefgh")
    chip.bootCommand = "sd abcdefghi"
    #expect(chip.bootCommand == "sd abcdefgh")
    chip.bootCommand = ""
    #expect(chip.bootCommand.isEmpty && Array(chip.clockRAM[18..<30]) == [UInt8](repeating: 0, count: 12))
}
// Compare the MacXT2 per-word carry implementation with a wide sum folded at the end.
// Updating an unchanged setting must preserve all 30 payload bytes and ignore old checksum bytes.
@Test func donorChecksumPreservesPayloadAndEndAroundCarry() {
    var chip = RTCSerial()
    var random: UInt32 = 0x4E56_5241
    for sample in 0..<4099 {
        var bytes = [UInt8](repeating: sample == 1 ? 0xFF : 0, count: 32)
        if sample == 2 {
            bytes[1] = 1
            bytes[2] = 0xFF
            bytes[3] = 0xFF
        } else if sample > 2 {
            for index in bytes.indices {
                random = random &* 1664525 &+ 1013904223
                bytes[index] = UInt8(truncatingIfNeeded: random >> 24)
            }
        }
        var total = stride(from: 0, to: 30, by: 2).reduce(0) {
            $0 + (Int(bytes[$1]) << 8) + Int(bytes[$1 + 1])
        }
        while total > 0xFFFF { total = (total & 0xFFFF) + (total >> 16) }
        let expected = UInt16(total) ^ 0xFFFF
        chip.clockRAM = bytes
        let verbose = chip.verboseBoot
        chip.verboseBoot = verbose
        let actual = chip.clockRAM
        #expect(actual.prefix(30).elementsEqual(bytes.prefix(30)))
        #expect(UInt16(actual[30]) << 8 | UInt16(actual[31]) == expected)
        #expect(sum(actual) == 0xFFFF)
        if sample == 0 { #expect(expected == 0xFFFF) }
        if sample == 1 { #expect(expected == 0) }
        if sample == 2 { #expect(expected == 0xFFFE) }
    }
}



@Test func keptBytesAreTakenAsGiven() {
    var chip = RTCSerial(memoryCode: 0x0249)
    let start = chip.clockRAM
    chip.clockRAM = [1, 2, 3]
    #expect(chip.clockRAM == start)
    var kept = start
    kept[2] = 0x55
    chip.clockRAM = kept
    #expect(chip.clockRAM == kept && sum(kept) != 0xFFFF)
    chip.reset()
    chip.resetInterface()
    #expect(chip.clockRAM == kept)
}
