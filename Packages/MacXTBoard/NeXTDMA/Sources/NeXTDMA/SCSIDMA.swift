/// The SCSI channel's burst buffer: up to 16 bytes, the first burst possibly starting `offset`
/// bytes in, and a flag saying a whole burst is waiting to move.
struct SCSIBurst {
    var bytes: [UInt8] = []
    var offset = 0
    var ready = false
    var toMemory = false

    var fill: Int { offset + bytes.count }

    mutating func restart(offset: Int) {
        // Keeps its storage: a burst a tick must not free and reallocate the buffer.
        bytes.removeAll(keepingCapacity: true)
        self.offset = offset
        ready = false
    }

    /// After a burst moved out completely, the next one starts at offset 0.
    mutating func settleIfEmpty() {
        if bytes.isEmpty { restart(offset: 0) }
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
        for i in 0..<4 { ram[at + i] = scsi.bytes[i] }
        scsi.bytes.removeFirst(4)
        scsiChannel.next += 4
        return true
    }

    private mutating func storeWords(ram: inout [UInt8], interrupts: inout UInt32) {
        while scsi.bytes.count >= 4, storeWord(ram: &ram, interrupts: &interrupts) {}
    }

    /// Reads one long from memory into the burst; false (after a bus fault) if out of RAM.
    private mutating func loadWord(ram: [UInt8]) -> Bool {
        guard let at = Self.index(scsiChannel.next, span: 4, in: ram.count) else {
            scsiChannel.busFault()
            return false
        }
        scsi.bytes += ram[at ..< at + 4]
        scsiChannel.next += 4
        return true
    }

    private mutating func offer(_ accept: (UInt8) -> Bool) {
        while let first = scsi.bytes.first, accept(first) { scsi.bytes.removeFirst() }
    }

    // MARK: ESP

    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard try receiving() else { return false }
        var filled = false
        if !scsi.ready {
            while scsi.fill < 16, let byte = nextByte() { scsi.bytes.append(byte) }
            if scsi.fill == 16 {
                scsi.ready = true
                filled = true
            }
        }
        if scsi.ready {
            storeWords(ram: &ram, interrupts: &interrupts)
            scsi.settleIfEmpty()
        }
        reachLimit(Port.scsi, &interrupts)
        return filled
    }

    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard scsiChannel.enabled else { return false }
        try checkSCSIAlignment()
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
        reachLimit(Port.scsi, &interrupts)
        return filled
    }

    public var scsiIdle: Bool {
        let ch = scsiChannel
        guard ch.enabled else { return true }
        return scsi.bytes.isEmpty && !scsi.ready && !ch.state.contains(.complete) && ch.next != ch.limit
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
                ram[at] = scsi.bytes.isEmpty ? 0 : scsi.bytes.removeFirst()
                scsiChannel.next += 1
            }
        } else {
            guard try receiving(), scsiChannel.next < scsiChannel.limit else { return }
            if scsi.bytes.count < 4 { scsi.bytes += Array(repeating: 0, count: 4 - scsi.bytes.count) }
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
                while scsi.bytes.count < 16, let byte = nextByte() { scsi.bytes.append(byte) }
                guard scsi.bytes.count == 16 else { break }
                scsi.ready = true
            }
            storeWords(ram: &ram, interrupts: &interrupts)
            guard scsi.bytes.isEmpty else { break }
            scsi.ready = false
        }
        reachLimit(Port.scsi, &interrupts)
    }

    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard scsiChannel.enabled || scsi.ready else { return }
        try checkSCSIAlignment()
        while (scsiChannel.enabled && scsiChannel.next < scsiChannel.limit) || scsi.ready {
            if !scsi.ready {
                while scsiChannel.next < scsiChannel.limit, scsi.bytes.count < 16, loadWord(ram: ram) {}
                guard scsi.bytes.count == 16 else { break }
                scsi.ready = true
            }
            offer(accept)
            guard scsi.bytes.isEmpty else { break }
            scsi.ready = false
        }
        reachLimit(Port.scsi, &interrupts)
    }
}
