// The nexus, as SCSI-2 calls the tie between the initiator and a target from the selection to
// the end of the command. The target has already executed its command: what is left is to carry
// its data across, then its status and message. CLEANROOM_SPEC.md, 3.4.

import SCSITargetKit

struct Nexus {
    /// The information phases a target here goes through, as the status register's low bits
    /// (manual, phase table).
    enum Phase: UInt8 { case dataOut = 0, dataIn = 1, status = 3, messageIn = 7 }

    let id: Int
    private let blockBytes: Int

    /// Data for the initiator, and how much of it has gone.
    private let supply: [UInt8]
    private var given = 0
    /// Bytes the target still wants, and those not yet passed on to it.
    private var wanted: Int
    private var held: [UInt8] = []

    private(set) var status: UInt8
    /// Status and message have been taken; the initiator has yet to let go of the acknowledge.
    var isAcknowledgeHeld = false

    init(id: Int, target: SCSITarget, reply: SCSITarget.Reply) {
        self.id = id
        blockBytes = target.blockSize
        supply = [UInt8](reply.data)
        wanted = reply.dataOut
        status = reply.status
        held.reserveCapacity(min(wanted, Self.heldLimit))
    }

    var phase: Phase {
        if wanted > 0 { return .dataOut }
        if given < supply.count { return .dataIn }
        return isAcknowledgeHeld ? .messageIn : .status
    }

    // MARK: Data in

    var left: Int { supply.count - given }

    mutating func nextByte() -> UInt8? {
        guard given < supply.count else { return nil }
        defer { given += 1 }
        return supply[given]
    }

    /// Up to sixteen bytes at once; those past `count` mean nothing.
    mutating func nextBytes(atMost limit: Int) -> (bytes: SIMD16<UInt8>, count: Int) {
        let count = min(16, limit, left)
        guard count > 0 else { return (.zero, 0) }
        defer { given += count }
        if left >= 16 {
            return (supply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: given, as: SIMD16<UInt8>.self) }, count)
        }
        var bytes = SIMD16<UInt8>.zero
        for index in 0..<count { bytes[index] = supply[given + index] }
        return (bytes, count)
    }

    /// Bytes nobody wants; answers how many there were, `limit` at most.
    mutating func skip(atMost limit: Int) -> Int {
        let count = min(limit, left)
        given += count
        return count
    }

    // MARK: Data out

    /// Bytes held back before they go to the target: one host write for a whole transfer, whose
    /// count is at most this, and not one for each block.
    private static let heldLimit = 65_536

    /// Bytes for the target, as many as it wants; answers how many it took. A refused write
    /// ends the data in the middle.
    mutating func take(_ bytes: SIMD16<UInt8>, count: Int, for target: inout SCSITarget?) -> Int {
        var taken = 0
        while taken < count, wanted > 0 {
            let run = min(count - taken, wanted, Self.heldLimit - held.count)
            if run == 16 {
                withUnsafeBytes(of: bytes) { held.append(contentsOf: $0) }
            } else {
                for index in taken..<(taken + run) { held.append(bytes[index]) }
            }
            taken += run
            wanted -= run
            if wanted == 0 || held.count == Self.heldLimit { passOn(to: &target) }
        }
        return taken
    }

    /// Every whole block held goes to the target in one write; part of a block stays. A target
    /// that refuses them, or is no longer there, wants no more and ends with CHECK CONDITION.
    mutating func passOn(to target: inout SCSITarget?) {
        let whole = held.count - held.count % blockBytes
        guard whole > 0 else { return }
        let accepted = target?.write(whole == held.count ? held : Array(held[..<whole])) ?? false
        held.removeFirst(whole)
        if !accepted {
            status = 2
            wanted = 0
        }
    }
}
