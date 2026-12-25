// The channels at work: each device's way of asking for bytes or handing them over. Every
// transfer goes the same way: is the channel enabled, is its buffer main memory (a bus exception
// if not), move the bytes, move next on, and finish the buffer at its limit.
// CLEANROOM_SPEC.md, 3.3 to 3.7.

import Intel82077
import MB8795Ethernet
import NeXTKMS
import NeXTOpticalController

private extension DMAController {
    /// Where the channel's next `count` bytes lie; nil, and a bus exception, if that is not all
    /// main memory.
    @inline(__always) mutating func bytesAhead(_ count: Int, of channel: Channel, in capacity: Int, _ interrupts: inout UInt32) -> Int? {
        if let offset = memory.locate(self[channel].leg.next, count, in: capacity) { return offset }
        update(channel, &interrupts) { $0.fault() }
        return nil
    }

    @inline(__always) mutating func finishAtLimit(_ channel: Channel, _ interrupts: inout UInt32) {
        if self[channel].leg.isFinished { update(channel, &interrupts) { $0.finishLeg() } }
    }

    @inline(__always) mutating func moveOn(_ count: Int, _ channel: Channel, _ interrupts: inout UInt32) {
        self[channel].leg.advance(count)
        finishAtLimit(channel, &interrupts)
    }
}

// MARK: SCSI and floppy

extension DMAController: FloppyDMA {
    /// One service of the channel going to memory: it takes the device's bytes until its
    /// line is full and then writes the line. True if a line was written.
    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        try receive(ram: &ram, interrupts: &interrupts) { line, room in
            while line.count < room, let byte = nextByte() { line.append(byte) }
        }
    }

    /// The same from a device that gives up to sixteen bytes at once: it is asked for as many as
    /// the line has room for, and answers with those and their count.
    public mutating func scsiReceive(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8],
                                     interrupts: inout UInt32) throws -> Bool {
        try receive(ram: &ram, interrupts: &interrupts) { line, room in
            guard line.count < room else { return }
            let next = nextBytes(room - line.count)
            line.append(next.bytes, count: next.count)
        }
    }

    @inline(__always) private mutating func receive(ram: inout [UInt8], interrupts: inout UInt32,
                                                    _ fill: (inout Quadword, Int) -> Void) throws -> Bool {
        guard self[.scsi].status.isSuperset(of: [.enabled, .toMemory]) else { return false }
        let stored = gatherLine(&ram, &interrupts, fill)
        finishAtLimit(.scsi, &interrupts)
        return stored
    }

    /// One service of the channel coming from memory: with its line given out it reads the next
    /// one, and hands the device bytes for as long as the device takes them. True if a line was
    /// read.
    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        try send(ram: ram, interrupts: &interrupts) { $0.giveOut(accept) }
    }

    /// The same to a device that takes up to sixteen bytes at once: it is given those and their
    /// count, and answers how many it took.
    public mutating func scsiSend(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        try send(ram: ram, interrupts: &interrupts) { $0.giveOut(acceptBytes) }
    }

    @inline(__always) private mutating func send(ram: [UInt8], interrupts: inout UInt32, _ giveOut: (inout Quadword) -> Void) throws -> Bool {
        guard self[.scsi].isEnabled else { return false }
        let fetches = line.isEmpty && !self[.scsi].leg.isFinished
        if fetches, !fetchLine(ram, &interrupts) { return false }
        giveOut(&line)
        finishAtLimit(.scsi, &interrupts)
        return fetches
    }

    /// Nothing for the channel to do until the device or the guest acts.
    public var scsiIdle: Bool { mutating get {
        let scsi = self[.scsi]
        guard scsi.isEnabled else { return true }
        return line.isEmpty && !scsi.status.contains(.complete) && !scsi.leg.isFinished
    } }

    /// The SCSI chip's flush going to memory: the bytes the line still holds are written, a long at
    /// most on the older chip and all of them on the turbo boards. NeXT's SCSI driver flushes eight
    /// times after a read on the older chip, once on the turbo boards. With nothing held nothing
    /// is written: memory then has what the device gave and no more, as in MacXT2, which stores
    /// each byte as it comes and has nothing to flush.
    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard self[.scsi].status.isSuperset(of: [.enabled, .toMemory]) else { return }
        let count = turbo ? line.count : min(4, line.count)
        guard count > 0 else { return }
        if storeLine(count, &ram, &interrupts) { finishAtLimit(.scsi, &interrupts) }
    }

    /// The floppy controller's bytes into memory through the SCSI channel: whole lines while
    /// there are bytes and room; a line not yet full waits for more.
    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        try floppyIn(ram: &ram, interrupts: &interrupts) { line, room in
            while line.count < room, let byte = nextByte() { line.append(byte) }
        }
    }

    public mutating func floppyToMemory(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8],
                                        interrupts: inout UInt32) throws {
        try floppyIn(ram: &ram, interrupts: &interrupts) { line, room in
            guard line.count < room else { return }
            let next = nextBytes(room - line.count)
            line.append(next.bytes, count: next.count)
        }
    }

    @inline(__always) private mutating func floppyIn(ram: inout [UInt8], interrupts: inout UInt32,
                                                     _ fill: (inout Quadword, Int) -> Void) throws {
        guard self[.scsi].isEnabled else { return }
        while gatherLine(&ram, &interrupts, fill) {}
        finishAtLimit(.scsi, &interrupts)
    }

    /// Memory to the floppy controller through the SCSI channel: line after line while the
    /// controller takes the bytes. A line already read is given out even after the channel
    /// stopped.
    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        try floppyOut(ram: ram, interrupts: &interrupts) { $0.giveOut(accept) }
    }

    public mutating func floppyFromMemory(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws {
        try floppyOut(ram: ram, interrupts: &interrupts) { $0.giveOut(acceptBytes) }
    }

    @inline(__always) private mutating func floppyOut(ram: [UInt8], interrupts: inout UInt32, _ giveOut: (inout Quadword) -> Void) throws {
        guard self[.scsi].isEnabled || !line.isEmpty else { return }
        repeat {
            if line.isEmpty {
                guard self[.scsi].isEnabled, !self[.scsi].leg.isFinished, fetchLine(ram, &interrupts) else { break }
            }
            giveOut(&line)
        } while line.isEmpty
        finishAtLimit(.scsi, &interrupts)
    }

    /// Fills the line from the device and, once it is full, writes it. True if it was written.
    @inline(__always) private mutating func gatherLine(_ ram: inout [UInt8], _ interrupts: inout UInt32,
                                                       _ fill: (inout Quadword, Int) -> Void) -> Bool {
        let room = self[.scsi].leg.lineLength
        guard room > 0 else { return false }
        fill(&line, room)
        return line.count == room && storeLine(room, &ram, &interrupts)
    }

    /// Writes the first bytes of the line at next. False if that is not main memory.
    private mutating func storeLine(_ count: Int, _ ram: inout [UInt8], _ interrupts: inout UInt32) -> Bool {
        guard let offset = bytesAhead(count, of: .scsi, in: ram.count, &interrupts) else { return false }
        memory.unload(&line, count, at: offset, in: &ram)
        self[.scsi].leg.advance(count)
        return true
    }

    /// Reads the line at next, with none held. False if that is not main memory.
    private mutating func fetchLine(_ ram: [UInt8], _ interrupts: inout UInt32) -> Bool {
        let count = self[.scsi].leg.lineLength
        guard let offset = bytesAhead(count, of: .scsi, in: ram.count, &interrupts) else { return false }
        memory.load(&line, count, at: offset, of: ram)
        self[.scsi].leg.advance(count)
        return true
    }
}

// MARK: Ethernet

extension DMAController: EthernetDMA {
    /// The end-of-packet bit of the transmit limit (nextdma.c).
    private static let endOfPacket: UInt32 = 0x8000_0000

    public var txFault: Bool { self[.ethernetTransmit].status.contains(.busFault) }
    public var rxFault: Bool { self[.ethernetReceive].status.contains(.busFault) }
    /// The receive channel finished a buffer, went on with the one it was chained to, and has not
    /// been answered: its interrupt stands, and where the frame ended is in the saved limit, which
    /// the next frame replaces.
    public var receiveChannelAwaitsItsDriver: Bool { self[.ethernetReceive].status.isSuperset(of: [.enabled, .complete]) }
    /// Where the last whole frame received ended.
    public var rxLimit: UInt32 { self[.ethernetReceive].savedLeg.limit }

    /// The transmit channel's buffer, next to its limit less the end-of-packet bit, appended to
    /// the bytes of the frame. Nil if the channel is not enabled; else whether the buffer ended
    /// the frame (its limit had the end-of-packet bit).
    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        guard self[.ethernetTransmit].isEnabled else { return nil }
        let leg = self[.ethernetTransmit].leg
        let end = leg.limit & ~Self.endOfPacket
        // A limit before next is taken for a bus exception [assumed: no guest gives one].
        guard end >= leg.next else {
            update(.ethernetTransmit, &interrupts) { $0.fault() }
            return false
        }
        let count = Int(end - leg.next)
        guard let offset = bytesAhead(count, of: .ethernetTransmit, in: ram.count, &interrupts) else { return false }
        memory.append(offset..<(offset + count), of: ram, to: &buffer)
        update(.ethernetTransmit, &interrupts) {
            $0.leg.next = end
            $0.finishLeg()
        }
        return leg.limit != end
    }

    /// Moves what the channel has room for of a received frame into memory. When the whole frame
    /// is in, the saved-limit register holds the address after its last byte: that is where NeXT's
    /// drivers were seen to read a frame's length (CLEANROOM_SPEC.md, "Ethernet receive: evidence").
    ///
    /// A turbo board's channel that stops with the frame, having no buffer to go on with, leaves
    /// next at the end of the quad longword the frame ended in. NEXTSTEP's kernel finds the end
    /// from there: next, less sixteen, plus the four bits the controller's register 7 has
    /// (`_dma_intr`, $0407CB2E-$0407CB5C, and `_en_recv`, $0409BBCA-$0409BBEE). On the other
    /// boards it takes next itself ($0407CB62).
    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard self[.ethernetReceive].isEnabled else { return }
        let leg = self[.ethernetReceive].leg
        guard leg.limit >= leg.next else { return update(.ethernetReceive, &interrupts) { $0.fault() } }
        let count = min(leg.length, packet.count - position)
        guard let offset = bytesAhead(count, of: .ethernetReceive, in: ram.count, &interrupts) else { return }
        memory.put(packet[position..<(position + count)], at: offset, in: &ram)
        position += count
        let frameIsIn = position == packet.count
        let nextStopsAtTheQuadLongwordsEnd = turbo && frameIsIn && !self[.ethernetReceive].status.contains(.chained)
        update(.ethernetReceive, &interrupts) {
            $0.leg.advance(count)
            if frameIsIn { $0.savedLeg.limit = $0.leg.next }
            if nextStopsAtTheQuadLongwordsEnd { $0.leg.next = $0.leg.next & ~15 &+ 16 }
            $0.finishLeg()
        }
    }
}

// MARK: Sound out

extension DMAController: SoundOutputDMA {
    /// The next bytes of the sound out channel's buffer for the converter, in whole frames of
    /// 16-bit stereo. A buffer is done when its last bytes are fetched, as on every other channel;
    /// bytes behind its last whole frame are passed over.
    public mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        // A buffer with nothing in it is done as well.
        while self[.soundOut].isEnabled {
            let left = self[.soundOut].leg.length, count = min(left, most) / 4 * 4
            guard count > 0 else {
                self[.soundOut].leg.next = self[.soundOut].leg.limit
                update(.soundOut, &interrupts) { $0.finishLeg() }
                continue
            }
            guard let offset = bytesAhead(count, of: .soundOut, in: ram.count, &interrupts) else { return 0..<0 }
            moveOn(left - count < 4 ? left : count, .soundOut, &interrupts)
            return offset..<(offset + count)
        }
        return 0..<0
    }

    /// Resolve the address-window offsets returned by soundOut through the fitted banks.
    public func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(range.count)
        memory.append(range, of: ram, to: &bytes)
        return bytes
    }
}

// MARK: Sound in

extension DMAController: SoundInputDMA {
    /// The microphone's bytes go into the channel's buffer and, when that is full, on into the one
    /// it is chained to.
    public mutating func soundIn(_ bytes: [UInt8], ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        var taken = 0
        while taken < bytes.count, self[.soundIn].hasWork {
            let count = min(bytes.count - taken, self[.soundIn].leg.length)
            guard let offset = bytesAhead(count, of: .soundIn, in: ram.count, &interrupts) else { break }
            memory.put(bytes[taken..<(taken + count)], at: offset, in: &ram)
            moveOn(count, .soundIn, &interrupts)
            taken += count
        }
        return taken
    }
}

// MARK: DSP, SCC and video

extension DMAController {
    public var dspReady: Bool { mutating get { self[.dsp].hasWork } }

    /// One byte between the DSP and memory. Answers the byte read (0 going to memory) and
    /// whether it was the buffer's last.
    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8], interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool) {
        guard dspReady, let offset = bytesAhead(1, of: .dsp, in: ram.count, &interrupts) else { return (0, false) }
        var answer: UInt8 = 0
        if toMemory { memory.put(byte, at: offset, in: &ram) } else { answer = memory.byte(at: offset, of: ram) }
        let isLast = self[.dsp].leg.length == 1
        moveOn(1, .dsp, &interrupts)
        return (answer, isLast)
    }

    public var sccTransmitReady: Bool { mutating get { self[.scc].hasWork && !self[.scc].status.contains(.toMemory) } }

    /// The next byte of the SCC channel's buffer for the serial chip.
    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
        guard sccTransmitReady, let offset = bytesAhead(1, of: .scc, in: ram.count, &interrupts) else { return nil }
        moveOn(1, .scc, &interrupts)
        return memory.byte(at: offset, of: ram)
    }

    /// The limit NeXT's software gives the video channel to have the interrupt: RETRACE_LIMIT of
    /// its bsd/dev/m68k/video.h, written by the kernel at $04097BF8 (as MacXT2 cites them).
    private static let retraceLimit: UInt32 = 0xEA

    /// A vertical retrace: with that limit the channel completes and interrupts. Other limits,
    /// other places in the frame, are not modelled.
    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard self[.video].leg.limit == Self.retraceLimit else { return }
        update(.video, &interrupts) { $0.status.insert(.complete) }
    }
}

// MARK: Optical

extension DMAController: OpticalDMA {
    /// The optical channel hands the storage processor up to `count` bytes of main memory.
    /// What the channel is seen to do for it is in NeXTOpticalController's CLEANROOM_SPEC.md,
    /// "Evidence".
    public mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8] {
        var bytes: [UInt8] = []
        if let range = claimOptical(count, ram.count, &interrupts) { memory.append(range, of: ram, to: &bytes) }
        return bytes
    }

    /// The optical channel takes bytes of the storage processor's into main memory.
    public mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        guard let range = claimOptical(bytes.count, ram.count, &interrupts) else { return 0 }
        memory.put(bytes.prefix(range.count), at: range.lowerBound, in: &ram)
        return range.count
    }

    /// The next bytes of main memory the optical channel is at, `count` of them at most, and
    /// the channel moved past them; nil when it is not enabled or has none left.
    private mutating func claimOptical(_ count: Int, _ capacity: Int, _ interrupts: inout UInt32) -> Range<Int>? {
        guard self[.disk].hasWork, count > 0 else { return nil }
        let length = min(count, self[.disk].leg.length)
        guard let offset = bytesAhead(length, of: .disk, in: capacity, &interrupts) else { return nil }
        moveOn(length, .disk, &interrupts)
        return offset..<(offset + length)
    }
}
