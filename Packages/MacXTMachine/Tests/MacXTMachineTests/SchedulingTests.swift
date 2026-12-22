import Foundation
import Testing
import SCSITargetKit
@testable import Intel82077
@testable import MacXTMachine

private func scheduledBoard(turbo: Bool, transfer: Bool) throws -> BoardRegisters {
    let image = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
    var board = BoardRegisters(turbo: turbo,
        scsiTargets: [0: try SCSITarget(image: image, medium: .disk)])
    try board.writeByte(0x04, at: 0x0201_4102) // the floppy controller leaves reset: its polling interrupt is due
    guard transfer else { return board }
    let base: UInt32 = 0x0201_4000
    try board.writeByte(7, at: base + 8)
    try board.writeByte(0, at: base + 4)
    try board.writeByte(0x80, at: base + 2)
    for byte: UInt8 in [0x28, 0, 0, 0, 0, 0, 0, 0, 16, 0] {
        try board.writeByte(byte, at: base + 2)
    }
    try board.writeByte(0x42, at: base + 3)
    #expect(try board.readByte(at: base + 5) == 0x18)
    _ = try board.writeDMALong(0x0400_0000, at: 0x0200_4210)
    _ = try board.writeDMALong(0x0400_2000, at: 0x0200_4014)
    _ = try board.writeDMALong(0x0005_0000, at: 0x0200_0010)
    try board.writeByte(0x38, at: base + 0x20)
    try board.writeByte(0, at: base)
    try board.writeByte(0x20, at: base + 1)
    try board.writeByte(0x90, at: base + 3)
    let quiet = board.scsiQuiet
    #expect(!quiet)
    return board
}

@Test func scheduledSCSIAdvanceMatchesIndividualTicks() throws {
    for turbo in [false, true] {
        for transfer in [false, true] {
            var batched = try scheduledBoard(turbo: turbo, transfer: transfer)
            var reference = try scheduledBoard(turbo: turbo, transfer: transfer)
            var fast = BusTiming(baseCPUFrequencyMHz: NeXTBus.cpuFrequencyMHz(turbo: turbo))
            var slow = BusTiming(baseCPUFrequencyMHz: NeXTBus.cpuFrequencyMHz(turbo: turbo))
            var actual = [UInt8](repeating: 0xA5, count: 16384)
            var expected = actual
            for count in [1, 3, 29, 100, 500, 10_000] {
                if !batched.scsiQuiet { #expect(fast.instructionsUntilNextDeviceDeadline(batched.outlook) == 0) }
                try fast.advance(instructions: count, board: &batched, ram: &actual)
                for _ in 0..<count { try slow.advanceDevicesByOneInstruction(board: &reference, ram: &expected) }
                #expect(actual == expected)
                #expect(batched.microseconds == reference.microseconds)
                #expect(batched.clockSeconds == reference.clockSeconds)
                #expect(batched.pendingInterruptBits == reference.pendingInterruptBits)
                #expect(batched.scsiServices == reference.scsiServices)
                let (batchedQuiet, referenceQuiet) = (batched.scsiQuiet, reference.scsiQuiet)
                #expect(batchedQuiet == referenceQuiet)
                #expect(batched.floppy.deadline == reference.floppy.deadline)
                #expect(fast.instructionsUntilNextDeviceDeadline(batched.outlook) == slow.instructionsUntilNextDeviceDeadline(reference.outlook))
                for address: UInt32 in [0x0200_0010, 0x0200_4010, 0x0200_4014] {
                    #expect(batched.readDMALong(at: address) == reference.readDMALong(at: address))
                }
            }
            if transfer {
                #expect(Array(actual.prefix(8192)) == (0..<8192).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
            }
            for register: UInt32 in [0, 1, 4, 5, 7] {
                #expect(try batched.readByte(at: 0x0201_4000 + register) == reference.readByte(at: 0x0201_4000 + register))
            }
        }
    }
}

@inline(never)
private func schedulingQueries(_ board: inout BoardRegisters, timing: BusTiming, rounds: Int) -> Int {
    var total = 0
    for i in 0..<rounds {
        board.microseconds = UInt64(i % 997)
        total += timing.instructionsUntilNextDeviceDeadline(board.outlook)
    }
    return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCHEDULING_BENCHMARK"] == "1"))
func scsiSchedulingBenchmark() throws {
    for transfer in [false, true] {
        var board = try scheduledBoard(turbo: false, transfer: transfer)
        var timing = BusTiming(baseCPUFrequencyMHz: 25)
        var ram = [UInt8](repeating: 0, count: 16384)
        try timing.advanceDevicesByOneInstruction(board: &board, ram: &ram)
        let expected = schedulingQueries(&board, timing: timing, rounds: 1_000_000)
        if transfer { #expect(expected == 0) }
        var samples: [Double] = []
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            let total = schedulingQueries(&board, timing: timing, rounds: 1_000_000)
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(total == expected)
        }
        print("scheduling busy=\(transfer) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected)")
    }
}

private func calmROM() -> Data {
    var rom = Data(repeating: 0, count: 0x2_0000)
    rom.replaceSubrange(0..<8, with: [0x04, 0, 0x10, 0, 0, 0, 0, 0x08])
    return rom
}

/// `BusTiming` remembers how long the devices need nothing and asks them again only after one
/// was touched. A bus that is moved on in stretches must be, at every stop, where a bus that is
/// moved on one tick at a time is, and what is left of its calm must be what the devices would
/// answer if asked now, whatever the guest and the host do in between.
@Test(arguments: MachineType.allCases)
func aRememberedCalmIsWhatTheDevicesWouldAnswer(type: MachineType) throws {
    var random = RepeatableNumbers(seededWith: 0x4E65_5854)
    var batched = try NeXTBus(rom: calmROM(), machine: type)
    var stepped = try NeXTBus(rom: calmROM(), machine: type)

    func onBoth<T: Equatable>(_ body: (inout NeXTBus) throws -> T) throws {
        let (one, other) = (try body(&batched), try body(&stepped))
        #expect(one == other)
    }
    var ticks = 0
    for _ in 0..<4000 {
        let value = UInt8(truncatingIfNeeded: random.next())
        switch random.next() % 12 {
        case 0: // the timer: a new count, started or stopped
            try onBoth { bus in
                try bus.writeByte(value & 1, at: 0x0201_6000)
                try bus.writeByte(value, at: 0x0201_6001)
                try bus.writeByte(value & 2 == 0 ? 0xC0 : 0, at: 0x0201_6004)
                return true
            }
        case 1: try onBoth { try $0.readByte(at: 0x0201_6004) }
        case 2: try onBoth { try $0.key(value & 0x3F, down: value & 0x80 == 0); return true }
        case 3: try onBoth { $0.mouse(dx: Int(value & 7), dy: 1, left: value & 8 != 0, right: false); return true }
        case 4: try onBoth { bus in // sound out, whose converter has a wait of its own
                try bus.writeByte(value & 1 == 0 ? 0x80 : 0, at: 0x0200_E000)
                return true
            }
        case 5: try onBoth { bus in // the floppy controller in and out of reset: its interrupt is due soon
                try bus.writeByte(value & 1 == 0 ? 0x04 : 0, at: 0x0201_4102)
                return true
            }
        case 6: try onBoth { try $0.longRead(at: NeXTBus.eventCounterBase) }
        case 7: try onBoth { try $0.readWord(at: NeXTBus.interruptStatusBase) }
        case 8: try onBoth { bus in
                let inROM = value & 1 == 0
                bus.useCPUClock(inROM: inROM)
                return true
            }
        default: break
        }
        let count = Int(random.next() % 3 == 0 ? random.next() % 4000 : random.next() % 12)
        _ = batched.quietInstructionCount()
        try batched.advance(instructions: count)
        for _ in 0..<count { try stepped.tick() }
        ticks += count
        #expect(batched.deviceMicroseconds == stepped.deviceMicroseconds)
        #expect(batched.pendingInterruptBits == stepped.pendingInterruptBits)
        if count > 0 { #expect(batched.quietInstructionCount() == stepped.quietInstructionCount()) }
    }
    #expect(ticks > 1_000_000)
    #expect(batched.deviceMicroseconds > 100_000)
}

/// The registers that change nothing when read answer a word or a long as they answer its bytes,
/// at the time of the reading instruction, and leave the batch running.
@Test func wideReadsOfQuietRegistersAreTheirBytes() throws {
    for type in [MachineType.cube, .cubeTurbo] {
        var wide = try NeXTBus(rom: calmROM(), machine: type)
        var bytes = try NeXTBus(rom: calmROM(), machine: type)
        try wide.advance(instructions: 1_234_567)
        for _ in 0..<1_234_567 { try bytes.tick() }
        for base: UInt32 in [0x0201_A000, 0x0200_7000, 0x0200_7800, 0x0200_D000, 0x0201_2000, 0x0200_E000] {
            wide.deviceTimeExact = false
            wide.runProgress(40)
            wide.needsAttention = false
            let long = base == 0x0200_E000 ? nil : try wide.longRead(at: base)
            let word = try wide.readWord(at: base)
            #expect(!wide.needsAttention)
            wide.deviceTimeExact = true
            try wide.catchUp(instructions: 41)
            for _ in 0..<40 { try bytes.tick() }
            let one = try (0..<4).map { UInt32(try bytes.readByte(at: base + $0)) }
            try bytes.tick()
            #expect(UInt32(word) == one[0] << 8 | one[1])
            if let long { #expect(long == one.reduce(0) { $0 << 8 | $1 }) }
            #expect(wide.deviceMicroseconds == bytes.deviceMicroseconds)
        }
    }
}

/// A repeatable source of numbers (xorshift64*).
private struct RepeatableNumbers {
    private var state: UInt64
    init(seededWith seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D >> 8
    }
}
