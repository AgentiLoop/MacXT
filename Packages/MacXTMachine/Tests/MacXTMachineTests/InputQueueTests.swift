import Foundation
import Testing
@testable import MacXTMachine

private func inputMachine() throws -> NeXTMachine {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x60, 0xFE])
    let machine = try NeXTMachine(rom: rom, model: .m68040)
    try enableInput(machine)
    return machine
}

private func enableInput(_ machine: NeXTMachine) throws {
    try machine.bus.writeByte(0x02, at: 0x0200_E002)
    try machine.bus.writeByte(0xC6, at: 0x0200_E003)
    try machine.bus.writeLong(0x01FF_FFF1, at: 0x0200_E004)
}

@Test func queuedInputPreservesOrderAndBackpressure() throws {
    let machine = try inputMachine()
    let reference = try inputMachine()
    var expected: [UInt32] = []
    var left = false, right = false
    func enqueue(_ index: Int) throws {
        switch index % 4 {
        case 0, 2:
            let down = index % 4 == 0
            machine.key(0x4A, modifiers: 0x02, down: down)
            try reference.bus.key(0x4A, modifiers: 0x02, down: down)
        case 1:
            left.toggle()
            machine.mouseButton(left: true, down: left)
            reference.bus.mouse(dx: 0, dy: 0, left: left, right: right)
        default:
            right.toggle()
            machine.mouseButton(left: false, down: right)
            reference.bus.mouse(dx: 0, dy: 0, left: left, right: right)
        }
        expected.append(try reference.bus.longRead(at: 0x0200_E008))
    }
    for index in 0..<2048 { try enqueue(index) }
    var consumed = 0
    while consumed < expected.count {
        try machine.run(instructions: 1)
        #expect(machine.bus.kmsRecordPending)
        // An unread record must block the next queued event, without overrun.
        try machine.run(instructions: 3)
        #expect(try machine.bus.readByte(at: 0x0200_E001) == 0xC0)
        #expect(try machine.bus.longRead(at: 0x0200_E008) == expected[consumed])
        consumed += 1
        if consumed == 1025 {
            for index in 2048..<4096 { try enqueue(index) }
        }
    }
    try machine.run(instructions: 1)
    #expect(!machine.bus.kmsRecordPending)
    // Refill after a complete drain.
    try enqueue(4096)
    try machine.run(instructions: 1)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == expected.last)
}

@Test func queuedInputResetDiscardsPartiallyConsumedBacklog() throws {
    let machine = try inputMachine()
    for _ in 0..<1024 { machine.key(0x4A, down: true) }
    for _ in 0..<513 {
        try machine.run(instructions: 1)
        _ = try machine.bus.longRead(at: 0x0200_E008)
    }
    machine.mouseMove(dx: 100, dy: -50)
    try machine.reset()
    try enableInput(machine)
    try machine.run(instructions: 1)
    #expect(!machine.bus.kmsRecordPending)
    machine.key(0x4A, modifiers: 0x02, down: false)
    try machine.run(instructions: 1)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == 0x1000_82CA)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_INPUT_BENCHMARK"] == "1"))
func inputQueueBenchmark() throws {
    for size in [1, 64, 4096, 32768] {
        var samples: [Double] = []
        var checksum: UInt64 = 0
        for _ in 0..<7 {
            let machine = try inputMachine()
            var elapsed: UInt64 = 0
            for _ in 0..<(32768 / size) {
                for index in 0..<size { machine.key(0x4A, down: index & 1 == 0) }
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<size {
                    try machine.run(instructions: 1)
                    checksum &+= UInt64(try machine.bus.longRead(at: 0x0200_E008))
                }
                elapsed += DispatchTime.now().uptimeNanoseconds - start
            }
            samples.append(Double(elapsed) / 1_000_000)
        }
        print("INPUT queue=\(size) events=32768 samples_ms=\(samples) median_ms=\(samples.sorted()[3]) checksum=\(checksum)")
    }
}

@Test func buttonWaitsForTheMotionBeforeIt() throws {
    let machine = try inputMachine()
    let reference = try inputMachine()
    // What the guest should see: every record of the motion made before the click, then the
    // click, then the motion made after it.
    var expected: [UInt32] = []
    func expectMotion(_ x: Int, _ y: Int, left: Bool) throws {
        var (x, y) = (x, y)
        while x != 0 || y != 0 {
            let record = MouseRecord.toward(x, y)
            x -= record.dx * record.factor
            y -= record.dy * record.factor
            reference.bus.mouse(dx: record.dx, dy: record.dy, left: left, right: false)
            expected.append(try reference.bus.longRead(at: 0x0200_E008))
        }
    }
    try expectMotion(300, -200, left: false)
    reference.bus.mouse(dx: 0, dy: 0, left: true, right: false)
    expected.append(try reference.bus.longRead(at: 0x0200_E008))
    try expectMotion(5, 0, left: true)

    machine.mouseMove(dx: 300, dy: -200)
    machine.mouseButton(left: true, down: true)
    machine.mouseMove(dx: 5, dy: 0)
    var seen: [UInt32] = []
    for _ in 0..<2_000_000 where seen.count < expected.count {
        try machine.run(instructions: 64)
        if machine.bus.kmsRecordPending { seen.append(try machine.bus.longRead(at: 0x0200_E008)) }
    }
    #expect(expected.count > 2)
    #expect(seen == expected)
}
@Test func moveAloneIsNotCancelledByTheMotionAfterIt() throws {
    let machine = try inputMachine()
    let reference = try inputMachine()
    var expected: [UInt32] = []
    for (x, y) in [(-2000, -1000), (40, 30)] {
        var (x, y) = (x, y)
        while x != 0 || y != 0 {
            let record = MouseRecord.toward(x, y)
            x -= record.dx * record.factor
            y -= record.dy * record.factor
            reference.bus.mouse(dx: record.dx, dy: record.dy, left: false, right: false)
            expected.append(try reference.bus.longRead(at: 0x0200_E008))
        }
    }
    machine.mouseMoveAlone(dx: -2000, dy: -1000)
    machine.mouseMove(dx: 40, dy: 30)
    var seen: [UInt32] = []
    for _ in 0..<2_000_000 where seen.count < expected.count {
        try machine.run(instructions: 64)
        if machine.bus.kmsRecordPending { seen.append(try machine.bus.longRead(at: 0x0200_E008)) }
    }
    #expect(seen == expected)
}
