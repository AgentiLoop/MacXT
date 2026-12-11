struct SCSIDMA {
    // SCSI receive staging: bursts are 16 bytes; explicit flush writes one longword.
    // How the SCSI channel drives the chip is not in NetBSD's headers; the behaviour
    // here is what the SCSI driver requires: whole bursts while the device keeps taking
    // them, and a flush when it stops.
    private var scsiFIFO: [UInt8] = []
    private var scsiOffset = 0
    private var scsiBurstReady = false
    var scsiToMemory = false

    mutating func initializeSCSI(offset: Int = 0) {
        scsiFIFO.removeAll(keepingCapacity: true)
        scsiOffset = offset
        scsiBurstReady = false
    }

    private func scsiEnabled(channel: DMAController.Channel) throws -> Bool {
        guard channel.csr & DMAController.enable != 0, scsiToMemory else { return false }
        guard channel.current[0] & 3 == 0, channel.current[1] & 15 == 0 else {
            throw DMAController.Unsupported.unalignedSCSI
        }
        return true
    }

    private mutating func storeSCSIWord(channel: inout DMAController.Channel, ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        let address = channel.current[0]
        guard address < channel.current[1] else { return false }
        guard let index = DMAController.ramIndex(address, ram: ram), index + 4 <= ram.count else {
            channel.csr = (channel.csr & ~DMAController.enable) | DMAController.complete | DMAController.busException
            channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
            return false
        }
        ram.replaceSubrange(index..<index + 4, with: scsiFIFO.prefix(4))
        scsiFIFO.removeFirst(4)
        channel.current[0] += 4
        return true
    }

    /// Services at most one burst per bus tick, including a retained full burst after
    /// the ESP has finished. Returns true on a new full burst for the ESP status latch.
    mutating func scsiReceive(channel: inout DMAController.Channel, nextByte: () -> UInt8?, ram: inout [UInt8],
                              interrupts: inout UInt32) throws -> Bool {
        guard try scsiEnabled(channel: channel) else { return false }
        var filled = false
        if !scsiBurstReady {
            while scsiOffset + scsiFIFO.count < 16, let byte = nextByte() { scsiFIFO.append(byte) }
            if scsiOffset + scsiFIFO.count == 16 { scsiBurstReady = true; filled = true }
        }
        if scsiBurstReady {
            while scsiFIFO.count >= 4 {
                if !storeSCSIWord(channel: &channel, ram: &ram, interrupts: &interrupts) { break }
            }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        }
        channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
        return filled
    }

    /// Memory to the device: at most one 16-byte burst per bus tick.
    /// `accept` returns false once the device takes no more. The transfer
    /// follows the SCSI phase, not the channel's direction bit. Returns true on a new
    /// full burst for the ESP status latch.
    mutating func scsiSend(channel: inout DMAController.Channel, accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard channel.csr & DMAController.enable != 0 else { return false }
        guard channel.current[0] & 3 == 0, channel.current[1] & 15 == 0 else { throw DMAController.Unsupported.unalignedSCSI }
        var filled = false
        if !scsiBurstReady {
            while channel.current[0] < channel.current[1] && scsiOffset + scsiFIFO.count < 16 {
                guard let index = DMAController.ramIndex(channel.current[0], ram: ram), index + 4 <= ram.count else {
                    channel.csr = (channel.csr & ~DMAController.enable) | DMAController.complete | DMAController.busException
                    break
                }
                scsiFIFO.append(contentsOf: ram[index..<index + 4])
                channel.current[0] += 4
            }
            if scsiOffset + scsiFIFO.count == 16 { scsiBurstReady = true; filled = true }
        }
        if scsiBurstReady {
            while let byte = scsiFIFO.first, accept(byte) { scsiFIFO.removeFirst() }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        }
        channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
        return filled
    }

    /// The floppy controller's use of the SCSI channel, toward memory (the floppy_select
    /// path): whole 16-byte bursts for as long as
    /// `nextByte` fills them and the channel has room. A burst the channel has no room for
    /// stays in the FIFO.
    mutating func floppyToMemory(channel: inout DMAController.Channel, nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channel.csr & DMAController.enable != 0 else { return }
        guard channel.current[0] & 3 == 0, channel.current[1] & 15 == 0 else { throw DMAController.Unsupported.unalignedSCSI }
        while channel.csr & DMAController.enable != 0 {
            if !scsiBurstReady {
                while scsiFIFO.count < 16, let byte = nextByte() { scsiFIFO.append(byte) }
                guard scsiFIFO.count == 16 else { break }
                scsiBurstReady = true
            }
            while scsiFIFO.count >= 4 {
                if !storeSCSIWord(channel: &channel, ram: &ram, interrupts: &interrupts) { break }
            }
            guard scsiFIFO.isEmpty else { break }
            scsiBurstReady = false
        }
        channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
    }

    /// The same from memory: bursts of 16 bytes, each handed on
    /// while `accept` takes them. A burst already taken from memory is handed on even
    /// after the channel has finished.
    mutating func floppyFromMemory(channel: inout DMAController.Channel, accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard channel.csr & DMAController.enable != 0 || scsiBurstReady else { return }
        guard channel.current[0] & 3 == 0, channel.current[1] & 15 == 0 else { throw DMAController.Unsupported.unalignedSCSI }
        while (channel.csr & DMAController.enable != 0 && channel.current[0] < channel.current[1]) || scsiBurstReady {
            if !scsiBurstReady {
                while channel.current[0] < channel.current[1] && scsiFIFO.count < 16 {
                    guard let index = DMAController.ramIndex(channel.current[0], ram: ram), index + 4 <= ram.count else {
                        channel.csr = (channel.csr & ~DMAController.enable) | DMAController.complete | DMAController.busException
                        break
                    }
                    scsiFIFO.append(contentsOf: ram[index..<index + 4])
                    channel.current[0] += 4
                }
                guard scsiFIFO.count == 16 else { break }
                scsiBurstReady = true
            }
            while let byte = scsiFIFO.first, accept(byte) { scsiFIFO.removeFirst() }
            guard scsiFIFO.isEmpty else { break }
            scsiBurstReady = false
        }
        channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
    }

    /// True while `scsiReceive` would change nothing with no byte arriving from the
    /// controller: the channel is off, or on with its FIFO empty and nothing to report.
    func scsiIdle(channel: DMAController.Channel) -> Bool {
        if channel.csr & DMAController.enable == 0 { return true }
        return scsiFIFO.isEmpty && !scsiBurstReady && channel.csr & DMAController.complete == 0
            && channel.current[0] != channel.current[1]
            && channel.current[0] & 3 == 0 && channel.current[1] & 15 == 0
    }

    /// Flush strobe pads a short word with zeros; even an empty FIFO writes a zero
    /// word while enabled. Neither padding nor flushing consumes the ESP count.
    /// A turbo board instead writes up to one 16-byte burst a byte at a time, zeros once
    /// the FIFO is empty, with no alignment rule — the turbo channel's own flush.
    mutating func scsiFlush(channel: inout DMAController.Channel, turbo: Bool, ram: inout [UInt8], interrupts: inout UInt32) throws {
        if turbo {
            guard channel.csr & DMAController.enable != 0, scsiToMemory else { return }
            for _ in 0..<16 where channel.current[0] < channel.current[1] {
                guard let index = DMAController.ramIndex(channel.current[0], ram: ram) else {
                    channel.csr = (channel.csr & ~DMAController.enable) | DMAController.complete | DMAController.busException
                    break
                }
                ram[index] = scsiFIFO.isEmpty ? 0 : scsiFIFO.removeFirst()
                channel.current[0] += 1
            }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
            channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
            return
        }
        guard try scsiEnabled(channel: channel), channel.current[0] < channel.current[1] else { return }
        while scsiFIFO.count < 4 { scsiFIFO.append(0) }
        _ = storeSCSIWord(channel: &channel, ram: &ram, interrupts: &interrupts)
        if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        channel.limitInterrupt(interrupt: DMAController.scsiInterrupt, interrupts: &interrupts)
    }
}
