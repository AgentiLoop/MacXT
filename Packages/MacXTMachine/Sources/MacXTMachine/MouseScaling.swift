// The mouse speed the guest's user has chosen (Preferences, Mouse), read from the guest's kernel
// so that the pointer lands where it is sent at any of them. From CLEANROOM_SPEC.md 3.8.2.
// Manual: none; how the kernels of NEXTSTEP 3.3 and OPENSTEP 4.2 keep it was read off their
//   memory with the first and the third speed set ([compat]).

/// NeXTSTEP multiplies a movement record by the factor of the last threshold its size is above,
/// or by 1.
struct MouseScaling: Equatable {
    var thresholds: [Int], factors: [Int]

    /// NeXTSTEP's default speed: "5 2 2 3 4 4 6 5 8 6 10".
    static let standard = MouseScaling(thresholds: [2, 3, 4, 5, 6], factors: [2, 4, 6, 8, 10])

    func factor(ofSize size: Int) -> Int {
        thresholds.lastIndex { size > $0 }.map { factors[$0] } ?? 1
    }

    /// In the kernel: room for 20 factors, for 20 thresholds, and how many there are, a long.
    static let bytes = 84

    /// What lies at `offset`, if it can be that and nothing else.
    init?(in memory: UnsafeRawBufferPointer, at offset: Int) {
        guard offset >= 0, offset + Self.bytes <= memory.count else { return nil }
        let levels = Int(UInt32(bigEndian: memory.loadUnaligned(fromByteOffset: offset + 80, as: UInt32.self)))
        guard 1...20 ~= levels else { return nil }
        func short(_ index: Int) -> Int { Int(Int16(bigEndian: memory.loadUnaligned(fromByteOffset: offset + index * 2, as: Int16.self))) }
        guard (levels..<20).allSatisfy({ short($0) == 0 && short(20 + $0) == 0 }) else { return nil }
        factors = (0..<levels).map(short)
        thresholds = (0..<levels).map { short(20 + $0) }
        guard factors.allSatisfy({ 1...127 ~= $0 }), thresholds.allSatisfy({ 1...63 ~= $0 }),
              zip(thresholds, thresholds.dropFirst()).allSatisfy(<), zip(factors, factors.dropFirst()).allSatisfy(<=) else { return nil }
    }

    init(thresholds: [Int], factors: [Int]) { (self.thresholds, self.factors) = (thresholds, factors) }

    /// Where the kernel has it, if there is one such place and no other.
    static func place(in memory: UnsafeRawBufferPointer) -> Int? {
        var found: Int?
        for offset in stride(from: 0, through: memory.count - bytes, by: 4) where MouseScaling(in: memory, at: offset) != nil {
            guard found == nil else { return nil }
            found = offset
        }
        return found
    }
}

extension MouseRecord {
    /// The record whose movement at this speed gets furthest toward (x, y) without passing it.
    static func toward(_ x: Int, _ y: Int, at speed: MouseScaling) -> MouseRecord {
        if speed == .standard { return toward(x, y) }
        let width = abs(x), height = abs(y), last = speed.thresholds.last ?? 0, most = speed.factors.last ?? 1
        var pick = MouseRecord(dx: Swift.min(63, width / most), dy: Swift.min(63, height / most), factor: most)
        if pick.dx + pick.dy <= last {
            pick = MouseRecord(dx: 0, dy: 0, factor: 1)
            for size in stride(from: last, to: 0, by: -1) {
                let factor = speed.factor(ofSize: size)
                guard size * factor > pick.reach else { continue }
                let dx = Swift.min(size, width / factor), dy = size - dx
                if dy <= height / factor { pick = MouseRecord(dx: dx, dy: dy, factor: factor) }
            }
        }
        return MouseRecord(dx: pick.dx * x.signum(), dy: pick.dy * y.signum(), factor: pick.factor)
    }
}

extension NeXTMachine {
    /// The guest's mouse speed now. Read for each record, as it changes when the user changes it,
    /// logs in or logs out; the kernel is searched for it once a second until it is found.
    func mouseScaling() -> MouseScaling {
        let kernel = Swift.min(0x20_0000, bus.ramBanks.megabytes[0] << 20)
        return bus.ramBytes.withUnsafeBytes { memory in
            let memory = UnsafeRawBufferPointer(rebasing: memory[..<Swift.min(kernel, memory.count)])
            if let place = desk.scalingAt, let speed = MouseScaling(in: memory, at: place) { return speed }
            guard instructions >= desk.nextScalingSearch else { return .standard }
            desk.nextScalingSearch = instructions + bus.instructions(forMicroseconds: 1_000_000)
            desk.scalingAt = MouseScaling.place(in: memory)
            return desk.scalingAt.flatMap { MouseScaling(in: memory, at: $0) } ?? .standard
        }
    }
}
