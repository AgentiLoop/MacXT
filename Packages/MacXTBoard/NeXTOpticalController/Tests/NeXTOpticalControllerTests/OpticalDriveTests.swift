import EmulatorMedia
import Foundation
import Testing
@testable import NeXTOpticalController

// The orders are those the NeXTcube's ROM and NEXTSTEP's kernel give, in their order.

/// Memory behind the channel: buffers one after the other, as the kernel chains them.
private struct Memory: OpticalDMA {
    var rooms: [Int] = []
    var bytes: [UInt8] = []

    mutating func take(_ count: Int) -> Int {
        guard let room = rooms.first else { return 0 }
        let now = min(room, count)
        rooms[0] -= now
        if rooms[0] == 0 { rooms.removeFirst() }
        return now
    }
    mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8] {
        let now = take(count)
        defer { bytes.removeFirst(now) }
        return Array(bytes.prefix(now))
    }
    mutating func opticalStore(_ new: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        let now = take(new.count)
        bytes += new.prefix(now)
        return now
    }
}

private final class Bench {
    var chip = OpticalController(drive: true), memory = Memory(), now: UInt64 = 0
    let file = FileManager.default.temporaryDirectory.appending(path: "optical-\(UUID().uuidString).img")
    private var ram: [UInt8] = [], interrupts: UInt32 = 0

    init(blocks: Int = 200, writable: Bool = true) throws {
        try Data((0..<blocks).flatMap { block in (0..<1024).map { UInt8(truncatingIfNeeded: block &* 31 &+ $0 &* 7) } }).write(to: file)
        chip.insert(try Media(url: file, writable: writable), now: now)
    }
    deinit { try? FileManager.default.removeItem(at: file) }

    static func block(_ number: Int) -> [UInt8] { (0..<1024).map { UInt8(truncatingIfNeeded: number &* 31 &+ $0 &* 7) } }

    /// Lets time pass, from one thing that is due to the next.
    func pass(_ time: UInt64) {
        let end = now + time
        while let due = chip.deadline, due <= end {
            now = max(now, due)
            chip.service(now: now, dma: &memory, ram: &ram, interrupts: &interrupts)
        }
        now = end
    }
    func write(_ register: Int, _ value: UInt8) { chip.writeByte(value, register: register, now: now) }
    func order(_ word: UInt16) {
        write(8, UInt8(word >> 8))
        write(9, UInt8(word & 255))
    }
    /// An order, and the word it asks for.
    func ask(_ word: UInt16) -> UInt16 {
        order(word)
        pass(100)
        write(7, 0)
        write(7, 0x20)
        return UInt16(chip.readByte(8)) << 8 | UInt16(chip.readByte(9))
    }
    /// A disk put in and looked after, the head on the way to `block` as the kernel sends it: it
    /// follows the spiral, from the track before.
    func start(_ work: UInt8, block: Int, count: UInt8, _ rooms: [Int]) {
        let track = 4149 + block / 16
        memory.rooms = rooms
        write(4, 0xFC)
        write(0, UInt8(track >> 8)); write(1, UInt8(track & 255)); write(2, 0x10 | UInt8(block % 16)); write(3, count)
        order(0x5900); pass(100)
        order(0xA001); pass(100)
        order(UInt16(track - 1 - 4096))
        write(7, 0)
        write(7, work)
    }
    var status: UInt8 { chip.readByte(4) }
}

@Test func aDiskPutInAsksToBeLookedAfter() throws {
    let bench = try Bench()
    #expect(bench.chip.hasDisk == true && bench.status == 0x01)
    #expect(bench.ask(0x2000) == 0x4200)            // no disk yet, nothing turns
    bench.pass(2_000_000)
    #expect(bench.status == 0x03 && bench.chip.interrupts == false)
    bench.write(5, 0x02)
    #expect(bench.chip.interrupts == true)
    #expect(bench.ask(0x2000) == 0x0004)            // loaded
    bench.order(0x5000)
    #expect(bench.status == 0x02)                   // at work
    bench.pass(100)
    #expect(bench.status == 0x01 && bench.chip.interrupts == false)
    #expect(bench.ask(0x3F00) == 0x0110 && bench.ask(0x2800) == 0)
    // Another drive is asked for: there is none.
    bench.write(6, 0x81)
    #expect(bench.status == 0)
    bench.write(6, 0x80)
    // Something it does not know.
    bench.order(0x7777); bench.pass(100)
    #expect(bench.status & 2 != 0 && bench.ask(0x2000) == 0x0020)
}

@Test func ejectingAndAnEmptyDrive() throws {
    let bench = try Bench()
    bench.pass(2_000_100)
    bench.order(0x5000); bench.pass(100)
    bench.order(0x5600)
    #expect(bench.chip.hasDisk == true)
    bench.pass(1_000_000)
    #expect(bench.chip.hasDisk == false && bench.status == 0x01)
    #expect(bench.ask(0x2000) == 0x4200)
    // The kernel learns it by the attention that follows an order to go somewhere.
    bench.order(0x1000); bench.pass(100_000)
    #expect(bench.status == 0x03)
    // Without a drive there is nothing of all this.
    var bare = OpticalController()
    bare.writeByte(0x20, register: 8)
    bare.writeByte(0, register: 9)
    bare.writeByte(0x02, register: 7)
    #expect(bare.hasDisk == nil && bare.interrupts == nil && bare.deadline == nil && bare.readByte(4) == 0 && bare.readByte(8) == 0x20)
}

@Test func blocksAreReadAcrossTracksAndBuffers() throws {
    let bench = try Bench()
    bench.pass(2_000_100)
    // From the middle of a track into the next; the buffers end inside blocks.
    bench.start(0x02, block: 28, count: 8, [700, 1500, 8192 - 2200])
    bench.pass(20_000)
    #expect(bench.status & 0xFC == 0 && bench.chip.readByte(7) == 0x02)
    bench.pass(130_000)
    #expect(bench.status & 0xFC == 0x0C && bench.chip.readByte(7) == 0 && bench.chip.readByte(3) == 0)
    #expect(bench.memory.bytes == (28..<36).flatMap(Bench.block))
    // Past the end of a short image, and beside the disk's own blocks, all is blank.
    bench.memory.bytes = []
    bench.start(0x02, block: 199, count: 2, [2048])
    bench.pass(200_000)
    #expect(bench.memory.bytes == Bench.block(199) + [UInt8](repeating: 0, count: 1024))
}

@Test func blocksAreErasedWrittenAndVerified() throws {
    let bench = try Bench()
    bench.pass(2_000_100)
    let new = (0..<3072).map { UInt8(truncatingIfNeeded: $0 / 5) }
    bench.start(0x04, block: 40, count: 3, [])
    bench.pass(100_000)
    #expect(bench.status & 0xFC == 0x04)
    bench.memory.bytes = new
    bench.start(0x01, block: 40, count: 3, [1000, 2072])
    bench.pass(100_000)
    #expect(bench.status & 0xFC == 0x04 && bench.memory.bytes.isEmpty)
    bench.start(0x08, block: 40, count: 3, [])
    bench.pass(100_000)
    #expect(bench.status & 0xFC == 0x0C)
    // 0 stands for 256 blocks: sixteen turns.
    bench.start(0x08, block: 40, count: 0, [])
    bench.pass(300_000)
    #expect(bench.status & 0xFC == 0)
    bench.pass(100_000)
    #expect(bench.status & 0xFC == 0x0C)
    let kept = try [UInt8](Data(contentsOf: bench.file))
    #expect(Array(kept[40 * 1024..<43 * 1024]) == new)
    #expect(Array(kept[..<(40 * 1024)]) == (0..<40).flatMap(Bench.block) && Array(kept[(43 * 1024)...]) == (43..<200).flatMap(Bench.block))
}

@Test func aProtectedDiskIsNotWritten() throws {
    let bench = try Bench(writable: false), before = try Data(contentsOf: bench.file)
    bench.pass(2_000_100)
    bench.order(0x5000); bench.pass(100)
    bench.order(0x4300); bench.pass(1_000)
    #expect(bench.status & 2 != 0 && bench.ask(0x2000) == 0x2000)
    bench.start(0x04, block: 3, count: 1, [])
    bench.pass(100_000)
    #expect(bench.status & 0x20 != 0)
    #expect(try Data(contentsOf: bench.file) == before)
}

@Test func aPassThatCannotEnd() throws {
    let bench = try Bench()
    bench.pass(2_000_100)
    // Memory is not there in time.
    bench.start(0x02, block: 28, count: 8, [1024, 100])
    bench.pass(100_000)
    #expect(bench.status & 0x80 != 0 && bench.chip.readByte(10) == 0x08 && bench.chip.readByte(3) == 7)
    // It is given a buffer after all, before the next block has gone by.
    bench.memory.bytes = []
    bench.start(0x02, block: 28, count: 1, [])
    while bench.chip.pass?.isMoving != true { bench.pass(10) }
    bench.memory.rooms = [1024]
    bench.chip.channelChanged(now: bench.now)
    bench.pass(10)
    #expect(bench.status & 0xFC == 0x0C && bench.memory.bytes == Bench.block(28))
    // The head stays on its track, and the block is on another.
    bench.start(0x02, block: 100, count: 1, [1024])
    bench.write(7, 0)
    bench.pass(30_000)
    bench.order(0x5A00); bench.pass(100)
    bench.write(0, 0x10); bench.write(1, 0)
    bench.write(7, 0x02)
    bench.pass(79_000)
    #expect(bench.status & 0xFC == 0)
    bench.pass(2_000)
    #expect(bench.status & 0xFC == 0x10)
    // A reset ends all; the disk stays, through that and through switching on again.
    bench.start(0x02, block: 28, count: 8, [8192])
    bench.write(4, 1)
    #expect(bench.chip.pass == nil && bench.status == 0x01)
    bench.chip.reset()
    #expect(bench.chip.hasDisk == true && bench.chip.deadline == nil)
    #expect(bench.ask(0x2000) == 0x0200)            // at rest
    bench.order(0x5300); bench.pass(1_999_000)
    #expect(bench.status == 0)
    bench.pass(1_000)
    #expect(bench.ask(0x2000) == 0)
}

/// The ROM may ask for the disk to turn while it is still on its way up.
@Test func turningIsWaitedForWhileADiskLoads() throws {
    let bench = try Bench()
    bench.pass(500_000)
    bench.order(0x5300)
    bench.pass(1_499_000)
    #expect(bench.status == 0)
    bench.pass(1_000)
    #expect(bench.status == 0x03)
}

private extension DiskPass {
    var isMoving: Bool { if case .moving = phase { true } else { false } }
}
