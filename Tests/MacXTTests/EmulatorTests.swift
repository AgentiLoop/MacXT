import EmulatorMedia
import Foundation
import Testing
@testable import MacXTCore

/// A ROM whose program is an endless loop, optionally changing a byte of video memory.
private func loopROM(drawing: Bool, at offset: Int = 0) -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    // ADDQ.B #1,$0B000000 + offset then BRA.S back to it, or BRA.S to itself.
    let address = (0..<4).map { UInt8(truncatingIfNeeded: (0x0B00_0000 + offset) >> (24 - 8 * $0)) }
    let program: [UInt8] = drawing ? [0x52, 0x39] + address + [0x60, 0xF8] : [0x60, 0xFE]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

/// Waits until the emulator has run `frames` more guest video frames (68 a second of
/// guest time) and returns the snapshots before and after.
private func run(_ emulator: Emulator, frames: Int, speed: MachineSpeed) throws -> (first: Emulator.Snapshot, last: Emulator.Snapshot) {
    let perFrame = NeXTBus.instructions(forMicroseconds: 1_000_000 / 68, speed: speed)
    let deadline = Date().addingTimeInterval(30)
    while emulator.latest().instructions < perFrame, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    let first = emulator.latest()
    while emulator.latest().instructions < first.instructions + frames * perFrame, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.005)
    }
    let last = emulator.latest()
    try #require(last.failure == nil && last.instructions >= first.instructions + frames * perFrame)
    return (first, last)
}

@Test(arguments: [false, true], MachineSpeed.allCases) func emulatorPublishesAPictureOnlyWhenItChanged(realSpeed: Bool, speed: MachineSpeed) throws {
    let still = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: false), model: .m68040, speed: speed))
    still.limitsSpeed = realSpeed
    still.start()
    defer { still.stop() }
    let idle = try run(still, frames: 3, speed: speed)
    #expect(idle.last.frame == idle.first.frame && idle.last.video == idle.first.video)

    let drawing = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true), model: .m68040, speed: speed))
    drawing.limitsSpeed = realSpeed
    drawing.longestDrawing = 0.05
    drawing.start()
    defer { drawing.stop() }
    // It never pauses, so its pictures are those taken after `longestDrawing`.
    let first = drawing.latest().frame
    let deadline = Date().addingTimeInterval(10)
    while drawing.latest().frame < first + 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    #expect(drawing.latest().frame >= first + 2)
}

@Test func pictureBytesEndAtTheLastPixelShown() throws {
    // 1120 x 832 with rows 1152 pixels apart: 2 bits a pixel, and 16 bits a pixel.
    #expect(BusMemory.pictureBytes(color: false, turbo: false, screen: .standard) == (831 * 1152 + 1120) / 4)
    #expect(BusMemory.pictureBytes(color: true, turbo: false, screen: .standard) == (831 * 1152 + 1120) * 2)
    // Turbo boards and the large screen have no gap between rows.
    #expect(BusMemory.pictureBytes(color: true, turbo: true, screen: .standard) == 1120 * 832 * 2)
    #expect(BusMemory.pictureBytes(color: true, turbo: true, screen: .hd) == 1920 * 1080 * 2)
    #expect(BusMemory.pictureBytes(color: false, turbo: true, screen: .hd) == 1920 * 1080 / 4)
    // The picture is the same from those bytes alone as from all of video memory.
    for machine in MachineType.allCases {
        var bus = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040, machine: machine).bus
        for index in bus.video.indices { bus.video[index] = UInt8(truncatingIfNeeded: index &* 37 &+ index >> 9) }
        #expect(bus.pictureBytes <= bus.video.count && bus.pictureBytes > 0)
        let part = Array(bus.video.prefix(bus.pictureBytes))
        #expect(NeXTBus.rgba(video: part, color: bus.color, turbo: bus.turbo, screen: bus.screen) == bus.rgbaFrame())
    }
}

@Test func emulatorKeepsAndComparesOnlyTheBytesOnTheScreen() throws {
    let bytes = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040).bus.pictureBytes
    let all = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040).bus.video.count
    try #require(bytes < all)

    // A guest that only ever writes video memory past the picture is shown no new picture.
    let unseen = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true, at: bytes), model: .m68040))
    unseen.longestDrawing = 0.05
    #expect(unseen.latest().video.count == bytes)
    unseen.start()
    defer { unseen.stop() }
    let quiet = try run(unseen, frames: 20, speed: .normal)
    #expect(quiet.last.frame == quiet.first.frame && quiet.last.video == quiet.first.video)

    // One that writes the last byte of the picture is.
    let seen = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true, at: bytes - 1), model: .m68040))
    seen.longestDrawing = 0.05
    seen.start()
    defer { seen.stop() }
    let first = seen.latest()
    let deadline = Date().addingTimeInterval(10)
    while seen.latest().frame < first.frame + 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    let last = seen.latest()
    #expect(last.frame >= first.frame + 2 && last.video.count == bytes && last.video[bytes - 1] != 0)
}

@Test func aResetMachineIsGivenTheLongDrawingLimitAgain() throws {
    let emulator = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true), model: .m68040))
    emulator.limitsSpeed = true
    emulator.longestDrawing = 0.4
    emulator.drawingInterval = 0.02
    emulator.start()
    defer { emulator.stop() }
    // The guest never stops drawing, so after its first picture it is shown every 0.02 s.
    let deadline = Date().addingTimeInterval(30)
    while emulator.latest().frame < 10, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    let before = emulator.latest()
    let long = Int(0.4 * 0.9 * Double(NeXTBus.instructions(forMicroseconds: 1_000_000, speed: .normal)))
    try #require(before.frame >= 10 && before.instructions > long)

    // Reset: the count of instructions starts again. What the machine draws now is new, and
    // must be given the long limit before it is shown unfinished, not the short interval.
    emulator.reset()
    var early = Set<Int>(), later: Emulator.Snapshot?
    while later == nil, Date() < deadline {
        let snapshot = emulator.latest()
        if snapshot.instructions < long {
            early.insert(snapshot.frame)
        } else if !early.isEmpty, let shown = early.first, snapshot.frame != shown {
            later = snapshot
        }
        Thread.sleep(forTimeInterval: 0.001)
    }
    #expect(early.count == 1, "pictures were shown \(early.count - 1) times before the long limit")
    #expect(later != nil)
}

/// A ROM that fills the first 48 KiB of video memory with one value, a byte at a time,
/// waits for 20,000 instructions and starts again with the next value. A fill takes
/// 885,000 instructions, 0.14 seconds of guest time: as long as the guest takes to redraw
/// a large window that is moved.
private func fillROM() -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    let delay: [UInt8] = Array(repeating: [UInt8(0x4E), UInt8(0x71)], count: 16).flatMap { $0 }
    let program: [UInt8] = [
        0x41, 0xF9, 0x0B, 0, 0, 0,      // LEA $0B000000,A0
        0x52, 0x00,                     // ADDQ.B #1,D0
        0x32, 0x3C, 0xBF, 0xFF,         // MOVE.W #$BFFF,D1
        0x10, 0xC0,                     // MOVE.B D0,(A0)+
    ] + delay + [                       // 16 NOPs
        0x51, 0xC9, 0xFF, 0xDC,         // DBF D1 to the MOVE.B
        0x32, 0x3C, 0x4E, 0x1F,         // MOVE.W #19999,D1
        0x51, 0xC9, 0xFF, 0xFE,         // DBF D1 to itself
        0x60, 0xC4,                     // BRA.S to the start
    ]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

@Test(arguments: [false, true], MachineSpeed.allCases) func emulatorPublishesOnlyFinishedDrawings(realSpeed: Bool, speed: MachineSpeed) throws {
    let emulator = Emulator(machine: try NeXTMachine(rom: fillROM(), model: .m68040, speed: speed))
    emulator.limitsSpeed = realSpeed
    // With the limits as the window app has them: a slow host must not cut a fill short,
    // and neither must the time a fill takes.
    emulator.start()
    defer { emulator.stop() }
    var seen: [Emulator.Snapshot] = [], unfinished = 0
    let deadline = Date().addingTimeInterval(30)
    while seen.count < 5, Date() < deadline {
        let snapshot = emulator.latest()
        if snapshot.frame > 0 && snapshot.frame != seen.last?.frame {
            seen.append(snapshot)
            // A picture taken during a fill holds two values.
            if !snapshot.video[..<0xC000].allSatisfy({ $0 == snapshot.video[0] }) { unfinished += 1 }
        }
        Thread.sleep(forTimeInterval: 0.001)
    }
    try #require(seen.count == 5)
    #expect(unfinished == 0)
    // One picture for each fill, also between the ones seen here.
    #expect(seen[4].frame - seen[0].frame == Int(seen[4].video[0] &- seen[0].video[0]))
}

@Test(arguments: [false, true], MachineSpeed.allCases) func emulatorShowsAGuestThatDrawsAllTheTime(realSpeed: Bool, speed: MachineSpeed) throws {
    let emulator = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true), model: .m68040, speed: speed))
    emulator.limitsSpeed = realSpeed
    emulator.longestDrawing = 0.05
    emulator.drawingInterval = 0.01
    emulator.start()
    defer { emulator.stop() }
    // It never pauses: the first picture comes after `longestDrawing`, and from then on
    // there is one every `drawingInterval`.
    let deadline = Date().addingTimeInterval(30)
    while emulator.latest().frame < 1, Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
    let first = emulator.latest()
    try #require(first.frame >= 1)
    let second = NeXTBus.instructions(forMicroseconds: 1_000_000, speed: speed)
    while emulator.latest().instructions < first.instructions + second / 5, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.002)
    }
    let last = emulator.latest()
    let pictures = Double(last.frame - first.frame), intervals = Double(last.instructions - first.instructions) / (Double(second) * 0.01)
    #expect(intervals >= 20 && pictures >= intervals * 0.5 && pictures <= intervals * 1.5)
}

/// A ROM that starts the 1 ms hardclock, then waits in a loop that only reads memory.
/// The level 6 handler counts in RAM at $04000200 and releases the interrupt.
private func timerROM() -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x78..<0x7C, with: [0, 0, 2, 0]) // level 6 autovector
    let program: [UInt8] = [
        0x23, 0xFC, 0x20, 0, 0, 0, 2, 0, 0x78, 0,    // MOVE.L #$20000000,$02007800 (mask)
        0x13, 0xFC, 0, 0x03, 2, 1, 0x60, 0,          // MOVE.B #$03,$02016000 (latch high)
        0x13, 0xFC, 0, 0xE8, 2, 1, 0x60, 1,          // MOVE.B #$E8,$02016001 (latch low)
        0x13, 0xFC, 0, 0xC0, 2, 1, 0x60, 4,          // MOVE.B #$C0,$02016004 (load, enable)
        0x46, 0xFC, 0x20, 0,                         // MOVE.W #$2000,SR
        0x4A, 0xB9, 4, 0, 1, 0,                      // TST.L $04000100
        0x60, 0xF8,                                  // BRA.S to the TST
    ]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    let handler: [UInt8] = [
        0x52, 0xB9, 4, 0, 2, 0,                      // ADDQ.L #1,$04000200
        0x4A, 0x39, 2, 1, 0x60, 4,                   // TST.B $02016004 (releases the interrupt)
        0x4E, 0x73,                                  // RTE
    ]
    rom.replaceSubrange(0x200..<0x200 + handler.count, with: handler)
    return rom
}

/// Runs in uneven pieces, so that batches begin and end everywhere.
private func runInPieces(_ machine: NeXTMachine, instructions total: Int, skippingIdle: Bool) throws {
    var piece = 0
    while machine.instructions < total {
        piece = piece % 787 + 113
        try machine.run(instructions: min(piece, total - machine.instructions), skippingIdle: skippingIdle)
    }
}

@Test(arguments: CPUModel.allCases, MachineSpeed.allCases) func batchedRunMatchesOneInstructionAtATime(model: CPUModel, speed: MachineSpeed) throws {
    let total = 200_000 * speed.rawValue
    let reference = try NeXTMachine(rom: timerROM(), model: model, speed: speed)
    try reference.runStepwise(instructions: total)
    // One interrupt per 6250 instructions, less the start.
    #expect(try reference.bus.readLong(at: 0x0400_0200) == 31)

    let batched = try NeXTMachine(rom: timerROM(), model: model, speed: speed)
    try runInPieces(batched, instructions: total, skippingIdle: false)
    #expect(batched.instructions == total && batched.idleInstructions == 0)
    #expect(batched.cpu.programCounter == reference.cpu.programCounter)
    #expect(batched.cpu.registerSnapshot.status == reference.cpu.registerSnapshot.status)
    #expect(batched.cpu.registerSnapshot.address == reference.cpu.registerSnapshot.address)
    #expect(batched.bus.ram == reference.bus.ram)
    #expect(try batched.bus.readLong(at: 0x0200_7000) == reference.bus.readLong(at: 0x0200_7000))
}

@Test(arguments: MachineSpeed.allCases) func idleLoopIsPassedOverWithoutLosingTime(speed: MachineSpeed) throws {
    let total = 200_000 * speed.rawValue
    let machine = try NeXTMachine(rom: timerROM(), model: .m68040, speed: speed)
    try runInPieces(machine, instructions: total, skippingIdle: true)
    #expect(machine.instructions == total)
    // The interrupts still arrive on time, and most of the waiting is not executed.
    #expect(try machine.bus.readLong(at: 0x0400_0200) == 31)
    #expect(machine.idleInstructions > total * 3 / 4)

    // A loop that changes memory is not idle.
    let busy = try NeXTMachine(rom: loopROM(drawing: true), model: .m68040, speed: speed)
    try runInPieces(busy, instructions: total, skippingIdle: true)
    #expect(busy.instructions == total && busy.idleInstructions == 0)
    #expect(busy.bus.video[0] == UInt8(truncatingIfNeeded: total / 2))
}

@Test(arguments: MachineType.allCases, MachineSpeed.allCases)
func superChargerScalesRAMWorkWithoutAcceleratingDeviceTime(board: MachineType, speed: MachineSpeed) throws {
    var rom = loopROM(drawing: false)
    // ADDQ.L #1,$04000200; BRA.S back: two instructions per RAM update.
    rom.replaceSubrange(0x100..<0x108, with: [0x52, 0xB9, 4, 0, 2, 0, 0x60, 0xF8])
    let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board, speed: speed)
    machine.bus.clockSeconds = 1_000_000
    let count = machine.bus.instructions(forMicroseconds: 32_000)
    let baselineCount = board.isTurbo ? 400_000 : 200_000
    #expect(count == baselineCount * speed.rawValue)
    try machine.run(instructions: count, skippingIdle: true)
    #expect(try machine.bus.readLong(at: 0x0400_0200) == UInt32(count / 2))
    #expect(machine.idleInstructions == 0)
    let baseline = try NeXTMachine(rom: rom, model: .m68040, machine: board)
    baseline.bus.clockSeconds = 1_000_000
    try baseline.run(instructions: baselineCount)
    #expect(try machine.bus.readLong(at: 0x0201_A000) == baseline.bus.readLong(at: 0x0201_A000))
    #expect(try machine.bus.readLong(at: 0x0200_7000) == baseline.bus.readLong(at: 0x0200_7000))
    #expect(machine.bus.clockSeconds == baseline.bus.clockSeconds)

    try machine.reset()
    #expect(machine.bus.speed == speed)
    #expect(machine.instructions == 0)
    try machine.bus.writeLong(0, at: 0x0400_0200)
    try machine.run(instructions: count)
    #expect(try machine.bus.readLong(at: 0x0400_0200) == UInt32(count / 2))
}

@Test(arguments: MachineType.allCases, MachineSpeed.allCases)
func superChargerKeepsPeripheralSecondsAndFractionalInstructionTime(board: MachineType, speed: MachineSpeed) throws {
    var reference = try NeXTBus(rom: loopROM(drawing: false), machine: board)
    var accelerated = try NeXTBus(rom: loopROM(drawing: false), machine: board, speed: speed)
    reference.clockSeconds = 1_000_000
    accelerated.clockSeconds = 1_000_000
    let second = reference.instructions(forMicroseconds: 1_000_000)
    #expect(second == (board.isTurbo ? 12_500_000 : 6_250_000))
    #expect(accelerated.instructionsPerSecond == second * speed.rawValue)
    try reference.advance(instructions: second)
    try accelerated.advance(instructions: second * speed.rawValue)
    #expect(accelerated.clockSeconds == 1_000_001)
    #expect(accelerated.clockSeconds == reference.clockSeconds)
    // Uneven ticks preserve sub-microsecond time across batch boundaries.
    for count in [1, 7, 19, 1, 333, 8, 1] {
        for _ in 0..<count { try reference.tick() }
        for _ in 0..<count * speed.rawValue { try accelerated.tick() }
        #expect(try accelerated.readLong(at: 0x0201_A000) == reference.readLong(at: 0x0201_A000))
        #expect(accelerated.quietInstructionCount() / speed.rawValue == reference.quietInstructionCount())
    }
}

@Test(arguments: MachineType.allCases, MachineSpeed.allCases)
func superChargerEmulatorPacesTheSelectedInstructionBudget(board: MachineType, speed: MachineSpeed) throws {
    let machine = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040, machine: board, speed: speed)
    let budget = machine.bus.instructions(forMicroseconds: 200_000)
    #expect(budget == (board.isTurbo ? 2_500_000 : 1_250_000) * speed.rawValue)
    let emulator = Emulator(machine: machine)
    emulator.limitsSpeed = true
    let start = ProcessInfo.processInfo.systemUptime
    emulator.start()
    defer { emulator.stop() }
    while emulator.latest().instructions < budget && ProcessInfo.processInfo.systemUptime - start < 10 {
        Thread.sleep(forTimeInterval: 0.002)
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    #expect(emulator.latest().failure == nil)
    #expect(emulator.latest().instructions >= budget)
    #expect(elapsed >= 0.19)
    // Broad enough for a loaded host, but catches a budget still paced at 1x.
    #expect(elapsed < 0.38)
}

@Test func emulatorDeliversHostFloppyEjectionToTheGuest() throws {
    var rom = loopROM(drawing: false)
    // MOVE.B $02014108,$0B000000; BRA.S back: show the guest-visible media ID.
    let program: [UInt8] = [0x13, 0xF9, 0x02, 0x01, 0x41, 0x08,
                           0x0B, 0, 0, 0, 0x60, 0xF4]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    let machine = try NeXTMachine(rom: rom, model: .m68040, floppyDrive: true)
    try machine.insert(Media(data: Data(count: 1_474_560)), in: .floppy)
    try #require(machine.bus.readByte(at: 0x0201_4108) == 2)
    try machine.run(instructions: 2)
    try #require(machine.bus.video[0] == 2)
    let emulator = Emulator(machine: machine)
    emulator.longestDrawing = 0.001
    emulator.drawingInterval = 0.001
    emulator.start()
    defer { emulator.stop() }

    func waitForMediaID(_ id: UInt8) throws {
        let deadline = Date().addingTimeInterval(5)
        while emulator.latest().video[0] != id, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        try #require(emulator.latest().failure == nil)
        try #require(emulator.latest().video[0] == id)
    }

    try waitForMediaID(2)
    emulator.insert(nil, in: .floppy)
    try waitForMediaID(0)
    #expect(emulator.latest().ejections[.floppy, default: 0] == 0)
    emulator.insert(Media(data: Data(count: 737_280)), in: .floppy)
    try waitForMediaID(3)
}
@Test func startupPictureWaitsForKernelAndFreshDrawing() {
    var picture = Emulator.StartupPicture(waitingForKernel: true)
    for writes in [0, 1, 100, 1_000] {
        picture.observe(kernelRunning: false, videoWrites: writes)
        #expect(picture.hidden)
    }
    picture.observe(kernelRunning: true, videoWrites: 1_001)
    #expect(picture.hidden)
    picture.observe(kernelRunning: true, videoWrites: 1_001)
    #expect(picture.hidden)
    picture.observe(kernelRunning: true, videoWrites: 1_002)
    #expect(!picture.hidden)
    picture.observe(kernelRunning: false, videoWrites: 1_003)
    #expect(!picture.hidden)
    picture = Emulator.StartupPicture(waitingForKernel: true)
    #expect(picture.hidden)
    var visible = Emulator.StartupPicture(waitingForKernel: false)
    visible.observe(kernelRunning: false, videoWrites: 10)
    #expect(!visible.hidden)
}

@Test(arguments: MachineType.allCases)
func startupPictureIsBlackWithoutChangingGuestMemory(board: MachineType) throws {
    let machine = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040, machine: board)
    machine.bus.video[0] = 0x5A
    let original = machine.bus.video
    let emulator = Emulator(machine: machine, hideStartupVideo: true)
    let black: UInt8 = machine.bus.color ? 0 : 0xFF
    #expect(emulator.latest().video == [UInt8](repeating: black, count: machine.bus.pictureBytes))
    #expect(machine.bus.video == original)
    let unfiltered = Emulator(machine: machine)
    #expect(unfiltered.latest().video == Array(original.prefix(machine.bus.pictureBytes)))
}

@Test func startupPictureDoesNotSuppressDimensionMachines() throws {
    let machine = try NeXTMachine(rom: loopROM(drawing: false), model: .m68040,
                                  dimensionROM: Data(repeating: 0, count: 128 * 1024))
    machine.bus.video[0] = 0x5A
    let normal = Emulator(machine: machine).latest()
    let filtered = Emulator(machine: machine, hideStartupVideo: true).latest()
    #expect(filtered.video == normal.video)
    #expect(filtered.dimension == normal.dimension)
    #expect(filtered.dimensionEnabled == normal.dimensionEnabled)
}

@Test func startupPictureHidesContinuousROMDrawing() throws {
    let emulator = Emulator(machine: try NeXTMachine(rom: loopROM(drawing: true), model: .m68040),
                            hideStartupVideo: true)
    emulator.longestDrawing = 0.001
    emulator.drawingInterval = 0.001
    emulator.start()
    defer { emulator.stop() }
    let snapshots = try run(emulator, frames: 5, speed: .normal)
    #expect(snapshots.last.frame == 0)
    #expect(snapshots.last.video.allSatisfy { $0 == 0xFF })
}

@Test func startupPictureRevealsSettledDrawingAndBlacksOutOnReset() throws {
    var rom = fillROM()
    // Identity-map instructions and data before enabling translation, then leave a
    // full batch without drawing so readiness cannot depend on host scheduling.
    let setup: [UInt8] = [
        0x20, 0x3C, 0, 0xFF, 0xC0, 0x40, // MOVE.L #$00FFC040,D0
        0x4E, 0x7B, 0, 4,                // MOVEC D0,ITT0
        0x4E, 0x7B, 0, 6,                // MOVEC D0,DTT0
        0x20, 0x3C, 0, 0, 0x80, 0,       // MOVE.L #$8000,D0
        0x4E, 0x7B, 0, 3,                // MOVEC D0,TC
        0x32, 0x3C, 0xFF, 0xFF,          // MOVE.W #$FFFF,D1
        0x51, 0xC9, 0xFF, 0xFE,          // DBF D1 to itself
    ]
    let drawing = Array(rom[0x100..<0x180])
    rom.replaceSubrange(0x100..<0x100 + setup.count + drawing.count, with: setup + drawing)
    let emulator = Emulator(machine: try NeXTMachine(rom: rom, model: .m68040), hideStartupVideo: true)
    emulator.limitsSpeed = true
    emulator.start()
    defer { emulator.stop() }
    let deadline = Date().addingTimeInterval(10)
    while emulator.latest().frame == 0, emulator.latest().failure == nil, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.001)
    }
    let shown = emulator.latest()
    try #require(shown.failure == nil)
    try #require(shown.frame > 0)
    #expect(shown.video[0] != 0xFF)
    #expect(shown.video[..<0xC000].allSatisfy { $0 == shown.video[0] })
    emulator.isPaused = true
    emulator.reset()
    while emulator.latest().video[0] != 0xFF, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.001)
    }
    let reset = emulator.latest()
    #expect(reset.failure == nil)
    #expect(reset.frame > shown.frame)
    #expect(reset.video.allSatisfy { $0 == 0xFF })
}
