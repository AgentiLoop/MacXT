import Testing
@testable import MacXTMachine

private let speeds = [MouseScaling(thresholds: [1, 6, 7, 8, 9], factors: [1, 2, 3, 5, 7]), .standard,
                      MouseScaling(thresholds: [2, 3, 4, 5, 6], factors: [2, 6, 10, 15, 22]), MouseScaling(thresholds: [1], factors: [1])]

private func kernel(_ speed: MouseScaling, at offset: Int, in memory: inout [UInt8]) {
    for (index, value) in (speed.factors + Array(repeating: 0, count: 20 - speed.factors.count) + speed.thresholds).enumerated() {
        memory[offset + index * 2 + 1] = UInt8(value)
    }
    memory[offset + 83] = UInt8(speed.factors.count)
}

/// Every record moves the guest's pointer by what MacXT believes, and all of them together to the place.
@Test(arguments: speeds) func recordsLandWhereTheyAreSentAtEverySpeed(speed: MouseScaling) {
    for (x, y) in [(300, 250), (-1748, 1030), (1, 0), (0, -7), (13, -13), (47, 2), (-9, -90), (2112, 1344)] {
        var left = (x, y), records = 0
        while left != (0, 0), records < 500 {
            let record = MouseRecord.toward(left.0, left.1, at: speed), size = abs(record.dx) + abs(record.dy)
            #expect(size > 0 && abs(record.dx) <= 63 && abs(record.dy) <= 63 && record.factor == speed.factor(ofSize: size))
            left = (left.0 - record.dx * record.factor, left.1 - record.dy * record.factor)
            records += 1
        }
        #expect(left == (0, 0), "\(x), \(y)")
    }
}

@Test func theSpeedIsFoundInTheKernelOnlyIfThereIsOnePlace() {
    var memory = [UInt8](repeating: 0, count: 65536)
    #expect(memory.withUnsafeBytes(MouseScaling.place) == nil)
    for speed in speeds {
        memory = [UInt8](repeating: 0, count: 65536)
        kernel(speed, at: 0x366C, in: &memory)
        #expect(memory.withUnsafeBytes(MouseScaling.place) == 0x366C)
        #expect(memory.withUnsafeBytes { MouseScaling(in: $0, at: 0x366C) } == speed)
    }
    kernel(.standard, at: 0x8000, in: &memory)
    #expect(memory.withUnsafeBytes(MouseScaling.place) == nil)
}
