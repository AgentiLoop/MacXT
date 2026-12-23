import Foundation
import os
import Testing
@testable import UserModeNetwork

private let home = DispatchQueue(label: "home"), work = DispatchQueue(label: "work")

private func call(_ id: UInt32, program: UInt32 = 100_003, version: UInt32 = 2, procedure: UInt32, _ arguments: XDRWriter = XDRWriter()) -> [UInt8] {
    XDRWriter().long(id).long(0).long(2).long(program).long(version).long(procedure).long(0).long(0).long(0).long(0).raw(arguments.bytes).bytes
}

/// Two programs' worth of calls, answered with how often it was asked.
private final class Rig {
    let programs = RemotePrograms(), asked = OSAllocatedUnfairLock(initialState: 0), replies = OSAllocatedUnfairLock(initialState: [[UInt8]]())
    init() {
        programs.add(RemoteProgram(number: 100_003, version: 2, port: 2049, changing: [9], queue: work) { [asked] call in
            let count = asked.withLock { $0 += 1; return $0 }
            return call.procedure < 18 ? .result(XDRWriter().long(count).bytes) : .noSuchProcedure
        })
    }
    /// The last reply, once all is quiet.
    func send(_ bytes: [UInt8], to port: UInt16 = 2049, from sender: UInt16 = 700) -> [UInt32]? {
        replies.withLock { $0 = [] }
        let taken = home.sync { programs.take(bytes[...], to: port, from: sender, home: home) { [replies] reply in replies.withLock { $0.append(reply) } } }
        guard taken else { return nil }
        home.sync {}; work.sync {}; home.sync {}
        return replies.withLock { $0.last }.map { reply in stride(from: 0, to: reply.count, by: 4).map { Fields(reply).long($0) } } ?? []
    }
}

@Test func aRepeatedCallIsNotCarriedOutTwice() {
    let rig = Rig()
    #expect(rig.send(call(1, procedure: 9)) == [1, 1, 0, 0, 0, 0, 1])
    #expect(rig.send(call(1, procedure: 9)) == [1, 1, 0, 0, 0, 0, 1])
    // From elsewhere, with other words, or one that changes nothing: a call of its own.
    #expect(rig.send(call(1, procedure: 9), from: 701)?.last == 2 && rig.send(call(2, procedure: 9))?.last == 3)
    #expect(rig.send(call(3, procedure: 4))?.last == 4 && rig.send(call(3, procedure: 4))?.last == 5)
}

@Test func theProgramIsFoundThroughThePortMapper() {
    let rig = Rig()
    func port(_ program: UInt32, _ transport: Int) -> [UInt32]? { rig.send(call(1, program: 100_000, procedure: 3, XDRWriter().long(program).long(2).long(transport).long(0)), to: 111) }
    #expect(port(100_003, 17)?.last == 2049 && port(100_003, 6)?.last == 0 && port(100_026, 17) == nil)
    let indirect = XDRWriter().long(UInt32(100_003)).long(2).long(0).opaque([])
    #expect(rig.send(call(2, program: 100_000, procedure: 5, indirect), to: 111) == [2, 1, 0, 0, 0, 0, 2049, 4, 1])
    #expect(rig.send(call(3, program: 100_000, procedure: 5, XDRWriter().long(UInt32(100_003)).long(3).long(0).opaque([])), to: 111) == [])
    #expect(rig.send(call(4, version: 3, procedure: 0)) == [4, 1, 0, 0, 0, 2, 2, 2] && rig.send(call(5, procedure: 18))?.last == 3)
    #expect(rig.send(call(6, program: 7, procedure: 0))?.last == 1 && rig.send(call(1, procedure: 0), to: 2050) == nil)
}

private func piece(_ id: UInt16, _ offset: Int, more: Bool, _ body: [UInt8]) -> (Fields, ArraySlice<UInt8>) {
    var header = [UInt8](repeating: 0, count: 20)
    header.replaceSubrange(4..<6, with: UserNetwork.bytes(id))
    header.replaceSubrange(6..<8, with: UserNetwork.bytes(UInt16(offset / 8) | (more ? 0x2000 : 0)))
    return (Fields(header), body[...])
}

@Test func packetsInPiecesArePutTogetherInAnyOrder() {
    let whole = (0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 13) }
    var reassembly = Reassembly()
    func add(_ id: UInt16, _ range: Range<Int>, more: Bool) -> [UInt8]? { let p = piece(id, range.lowerBound, more: more, Array(whole[range])); return reassembly.add(p.0, body: p.1) }
    let a = add(1, 2960..<4000, more: false), b = add(1, 0..<1480, more: true), again = add(1, 0..<1480, more: true), c = add(1, 1480..<2960, more: true)
    #expect(a == nil && b == nil && again == nil && c == whole)
    // One that overlaps spoils the packet; what follows begins another.
    _ = add(2, 0..<1480, more: true)
    let bad = add(2, 800..<1600, more: true), rest = add(2, 1480..<4000, more: false)
    #expect(bad == nil && rest == nil)
    // The oldest of nine gives way.
    for id in UInt16(10)..<19 { _ = add(id, 0..<1480, more: true) }
    let lost = add(10, 1480..<4000, more: false), kept = add(18, 1480..<4000, more: false)
    #expect(lost == nil && kept == whole)
}
