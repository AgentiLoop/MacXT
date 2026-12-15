/// The SCSI channel's burst buffer: up to 16 bytes, the first burst possibly starting `offset`
/// bytes in, and a flag saying a whole burst is waiting to move.
///
/// The bytes waiting are `storage[head ..< tail]` in fixed storage: taking bytes from the
/// front moves an index instead of shifting the rest down, and the buffer never reallocates.
struct SCSIBurst {
    private static let capacity = 32
    private var storage = [UInt8](repeating: 0, count: SCSIBurst.capacity)
    private var head = 0
    private var tail = 0
    var offset = 0
    var ready = false
    var toMemory = false

    var count: Int { tail - head }
    var isEmpty: Bool { head == tail }
    var first: UInt8? { head == tail ? nil : storage[head] }
    var fill: Int { offset + count }

    mutating func restart(offset: Int) {
        (head, tail) = (0, 0)
        self.offset = offset
        ready = false
    }

    /// After a burst moved out completely, the next one starts at offset 0.
    mutating func settleIfEmpty() {
        if isEmpty { restart(offset: 0) }
    }

    /// Room for `n` more bytes at the tail, moving what waits to the front if need be.
    private mutating func makeRoom(_ n: Int) {
        guard tail + n > Self.capacity else { return }
        let waiting = count
        for i in 0..<waiting { storage[i] = storage[head + i] }
        (head, tail) = (0, waiting)
    }

    mutating func append(_ byte: UInt8) {
        makeRoom(1)
        storage[tail] = byte
        tail += 1
    }

    /// Appends the four bytes of `ram` from `at`.
    mutating func appendWord(_ ram: [UInt8], at: Int) {
        makeRoom(4)
        ram.withUnsafeBufferPointer { source in
            storage.withUnsafeMutableBufferPointer { destination in
                (destination.baseAddress! + tail).update(from: source.baseAddress! + at, count: 4)
            }
        }
        tail += 4
    }

    /// Pads with zeros up to `n` bytes.
    mutating func pad(to n: Int) {
        while count < n { append(0) }
    }

    mutating func removeFirst() -> UInt8 {
        let byte = storage[head]
        head += 1
        if head == tail { (head, tail) = (0, 0) }
        return byte
    }

    /// Moves the first four bytes into `ram` from `at`.
    mutating func moveWord(into ram: inout [UInt8], at: Int) {
        moveWords(into: &ram, at: at, count: 4)
    }

    mutating func moveWords(into ram: inout [UInt8], at: Int, count: Int) {
        storage.withUnsafeBufferPointer { source in
            ram.withUnsafeMutableBufferPointer { destination in
                (destination.baseAddress! + at).update(from: source.baseAddress! + head, count: count)
            }
        }
        head += count
        if head == tail { (head, tail) = (0, 0) }
    }
}

/// SCSI and floppy traffic through DMA channel 0.
extension DMAController {
    // Changed in place: no copy of the channel (and its pointer arrays) per update.
    private var scsiChannel: Channel {
        get { channels[Port.scsi] }
        _modify { yield &channels[Port.scsi] }
    }

    private func checkSCSIAlignment() throws {
        guard scsiChannel.next & 3 == 0, scsiChannel.limit & 15 == 0 else { throw Unsupported.unalignedSCSI }
    }

    /// True when the channel is set up to move device data into memory.
    private func receiving() throws -> Bool {
        guard scsiChannel.enabled, scsi.toMemory else { return false }
        try checkSCSIAlignment()
        return true
    }

    /// Writes the burst's first long to memory.
    private mutating func storeWord(ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        guard scsiChannel.next < scsiChannel.limit else { return false }
        guard let at = Self.index(scsiChannel.next, span: 4, in: ram.count) else {
            scsiChannel.busFault()
            reachLimit(Port.scsi, &interrupts)
            return false
        }
        scsi.moveWord(into: &ram, at: at)
        scsiChannel.next += 4
        return true
    }

    private mutating func storeWords(ram: inout [UInt8], interrupts: inout UInt32) {
        let next = scsiChannel.next
        guard scsi.count >= 4, next < scsiChannel.limit else { return }
        let count = min(scsi.count & ~3, Int(scsiChannel.limit - next))
        guard let at = Self.index(next, span: count, in: ram.count) else {
            // Preserve complete-word progress and the first failing address at RAM's edge.
            while scsi.count >= 4, storeWord(ram: &ram, interrupts: &interrupts) {}
            return
        }
        scsi.moveWords(into: &ram, at: at, count: count)
        scsiChannel.next += UInt32(count)
    }

    /// Reads one long from memory into the burst; false (after a bus fault) if out of RAM.
    private mutating func loadWord(ram: [UInt8]) -> Bool {
        guard let at = Self.index(scsiChannel.next, span: 4, in: ram.count) else {
            scsiChannel.busFault()
            return false
        }
        scsi.appendWord(ram, at: at)
        scsiChannel.next += 4
        return true
    }

    private mutating func offer(_ accept: (UInt8) -> Bool) {
        while let first = scsi.first, accept(first) { _ = scsi.removeFirst() }
    }

    // MARK: ESP

    /// One service moves up to `scsiBurstsPerService` 16-byte bursts (the Super Charger's
    /// pretend 1024- or 2048-byte buffer), stopping early at a short burst or the channel's limit,
    /// so residues and limit interrupts are the same as with one 16-byte burst.
    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard try receiving() else { return false }
        var filled = false
        for _ in 0..<scsiBurstsPerService {
            let one = receiveBurst(nextByte: nextByte, ram: &ram, interrupts: &interrupts)
            filled = filled || one
            let atLimit = scsiChannel.next == scsiChannel.limit
            reachLimit(Port.scsi, &interrupts)
            guard one, !atLimit, scsi.isEmpty, try receiving() else { break }
        }
        return filled
    }

    private mutating func receiveBurst(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        var filled = false
        if !scsi.ready {
            while scsi.fill < 16, let byte = nextByte() { scsi.append(byte) }
            if scsi.fill == 16 {
                scsi.ready = true
                filled = true
            }
        }
        if scsi.ready {
            storeWords(ram: &ram, interrupts: &interrupts)
            scsi.settleIfEmpty()
        }
        return filled
    }

    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard scsiChannel.enabled else { return false }
        try checkSCSIAlignment()
        var filled = false
        for _ in 0..<scsiBurstsPerService {
            let one = sendBurst(accept: accept, ram: ram)
            filled = filled || one
            let atLimit = scsiChannel.next == scsiChannel.limit
            reachLimit(Port.scsi, &interrupts)
            guard one, !atLimit, scsi.isEmpty, scsiChannel.enabled else { break }
        }
        return filled
    }

    private mutating func sendBurst(accept: (UInt8) -> Bool, ram: [UInt8]) -> Bool {
        var filled = false
        if !scsi.ready {
            while scsiChannel.next < scsiChannel.limit, scsi.fill < 16, loadWord(ram: ram) {}
            if scsi.fill == 16 {
                scsi.ready = true
                filled = true
            }
        }
        if scsi.ready {
            offer(accept)
            scsi.settleIfEmpty()
        }
        return filled
    }

    public var scsiIdle: Bool {
        let ch = scsiChannel
        guard ch.enabled else { return true }
        return scsi.isEmpty && !scsi.ready && !ch.state.contains(.complete) && ch.next != ch.limit
            && ch.next & 3 == 0 && ch.limit & 15 == 0
    }

    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        if turbo {
            guard scsiChannel.enabled, scsi.toMemory else { return }
            for _ in 0..<16 where scsiChannel.next < scsiChannel.limit {
                guard let at = Self.index(scsiChannel.next, in: ram.count) else {
                    scsiChannel.busFault()
                    break
                }
                ram[at] = scsi.isEmpty ? 0 : scsi.removeFirst()
                scsiChannel.next += 1
            }
        } else {
            guard try receiving(), scsiChannel.next < scsiChannel.limit else { return }
            scsi.pad(to: 4)
            _ = storeWord(ram: &ram, interrupts: &interrupts)
        }
        scsi.settleIfEmpty()
        reachLimit(Port.scsi, &interrupts)
    }

    // MARK: Floppy

    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard scsiChannel.enabled else { return }
        try checkSCSIAlignment()
        while scsiChannel.enabled {
            if !scsi.ready {
                while scsi.count < 16, let byte = nextByte() { scsi.append(byte) }
                guard scsi.count == 16 else { break }
                scsi.ready = true
            }
            storeWords(ram: &ram, interrupts: &interrupts)
            guard scsi.isEmpty else { break }
            scsi.ready = false
        }
        reachLimit(Port.scsi, &interrupts)
    }

    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard scsiChannel.enabled || scsi.ready else { return }
        try checkSCSIAlignment()
        while (scsiChannel.enabled && scsiChannel.next < scsiChannel.limit) || scsi.ready {
            if !scsi.ready {
                while scsiChannel.next < scsiChannel.limit, scsi.count < 16, loadWord(ram: ram) {}
                guard scsi.count == 16 else { break }
                scsi.ready = true
            }
            offer(accept)
            guard scsi.isEmpty else { break }
            scsi.ready = false
        }
        reachLimit(Port.scsi, &interrupts)
    }
}
