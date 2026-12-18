// Manual: NetBSD sys/arch/next68k/include/cpu.h and dev/nextdmareg.h (channel addresses, CSR bits,
//   next/limit/start/stop registers, interrupt bits). Burst behaviour is in no manual the project
//   holds ([compat] in CLEANROOM_SPEC.md).

import Intel82077
import MB8795Ethernet
import NeXTKMS
import NeXTOpticalController

public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA {
    public enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive, unalignedOptical, unalignedSCSI
        public var description: String {
            switch self {
            case .memoryToMemory: return "Unimplemented DMA memory-to-memory transfer"
            case .unalignedEthernetReceive: return "Unimplemented unaligned Ethernet receive DMA buffer"
            case .unalignedOptical: return "Unimplemented unaligned optical DMA buffer"
            case .unalignedSCSI: return "Unimplemented unaligned SCSI DMA buffer"
            }
        }
    }
    public enum Register { case csr, saved(Int), current(Int), initial }
    public static let ramBase: UInt32 = 0x0400_0000
    public static var scsiIRQ: UInt32 { 0x0400_0000 }
    public var turbo = false
    public private(set) var rxNibble: UInt8 = 0
    public var ethernetStarted = false
    public var scsiBurstsPerService = 1
    /// Counts the transfers that wrote main memory (wrapping): a change tells the bus that
    /// RAM changed behind the CPU's back.
    public private(set) var memoryStores = 0
    /// The span of RAM (offsets) written since `takeStoredSpan` last answered, nil if none.
    private var storedLow = Int.max, storedHigh = 0
    private mutating func stored(at offset: Int, count: Int) {
        memoryStores &+= 1
        storedLow = min(storedLow, offset)
        storedHigh = max(storedHigh, offset + count)
    }
    /// What was written to RAM since the last time this was asked, as one span of offsets
    /// (the least and the most address any store reached), and forgets it.
    public mutating func takeStoredSpan() -> Range<Int>? {
        defer { storedLow = Int.max; storedHigh = 0 }
        return storedLow < storedHigh ? storedLow..<storedHigh : nil
    }
    var scsi = SCSIBurst()

    private struct Channel {
        var status: UInt32 = 0
        var saved = [UInt32](repeating: 0, count: 4)
        var pointers = [UInt32](repeating: 0, count: 4)
        var next: UInt32 {
            get { pointers[0] }
            set { pointers[0] = newValue }
        }
        var limit: UInt32 {
            get { pointers[1] }
            set { pointers[1] = newValue }
        }
        var enabled: Bool { status & 0x0100_0000 != 0 }
        var chained: Bool { status & 0x0200_0000 != 0 }
        var complete: Bool { status & 0x0800_0000 != 0 }
        mutating func fault() { status = (status & ~0x0100_0000) | 0x1800_0000 }
        mutating func chain() {
            next = pointers[2]
            limit = pointers[3]
            status &= ~0x0200_0000
        }
    }
    private var channels = [Channel](repeating: Channel(), count: 12)
    private var optical = SCSIBurst()
    private var soundOutstanding = false
    private var sccToMemory = false
    private static let offsets: [UInt32] = [0x10, 0x40, 0x50, 0x80, 0x90, 0xC0, 0xD0, 0x110, 0x150, 0x180, 0x1C0, 0x1D0]
    private static let lines: [UInt32] = [0x0400_0000, 0x0080_0000, 0x0200_0000, 0x0040_0000, 0x0100_0000, 0x0020_0000, 0x0010_0000, 0x1000_0000, 0x0800_0000, 0x20, 0x0004_0000, 0x0008_0000]

    public init() {}
    public static func register(at address: UInt32) -> (channel: Int, register: Register)? {
        guard (0x0200_0000..<0x0202_0000).contains(address), address & 3 == 0 else { return nil }
        let offset = (address - 0x0200_0000) & ~0x1000
        for (channel, base) in offsets.enumerated() {
            if offset == base { return (channel, .csr) }
            if offset >= base + 0x4000 && offset <= base + 0x400C {
                return (channel, .current(Int((offset - base - 0x4000) / 4)))
            }
            if [0, 1, 3, 7, 8].contains(channel), offset >= base + 0x3FF0, offset <= base + 0x3FFC {
                return (channel, .saved(Int((offset - base - 0x3FF0) / 4)))
            }
            if channel != 5 && channel != 9 && offset == base + 0x4200 { return (channel, .initial) }
        }
        return nil
    }
    public func longRead(channel: Int, register: Register) -> UInt32 {
        switch register {
        case .csr: return channels[channel].status
        case let .saved(index): return channels[channel].saved[index]
        case let .current(index): return channels[channel].pointers[index]
        case .initial: return channels[channel].next
        }
    }
    public mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case let .saved(index): channels[channel].saved[index] = value
        case let .current(index): channels[channel].pointers[index] = value
        case .initial:
            channels[channel].next = value
            if channel == 0 { scsi.restart(offset: Int(value & 15)) }
        case .csr:
            let initialize = value & (turbo ? 0x0080_0000 : 0x0020_0000) != 0
            if channel == 0 {
                scsi.toMemory = value & 0x0004_0000 != 0
                if initialize { scsi.restart(offset: 0) }
            }
            if channel == 5 { sccToMemory = value & 0x0004_0000 != 0 }
            if value & 0x0010_0000 != 0 { channels[channel].status &= ~0x0B00_0000 }
            if channel == 2 && initialize { optical.restart(offset: 0) }
            if value & 0x0002_0000 != 0 { channels[channel].status |= 0x0200_0000 }
            if value & 0x0001_0000 != 0 && (turbo || channel < 10 || channels[channel].next != channels[channel].limit) {
                channels[channel].status |= 0x0100_0000
            }
            if value & 0x0008_0000 != 0 && (turbo || channels[channel].enabled) { channels[channel].status &= ~0x0800_0000 }
            if channel == 7 || channel == 8 { ethernetStarted = true }
            if !channels[channel].complete { interrupts &= ~Self.lines[channel] }
            if !turbo && channel >= 10 && value & 0x0001_0000 != 0 && channels[10].enabled && channels[11].enabled {
                throw Unsupported.memoryToMemory
            }
        }
    }
    public mutating func reset() {
        for index in channels.indices { channels[index].status = 0 }
        soundOutstanding = false
        scsi.restart(offset: 0)
        scsi.toMemory = false
        sccToMemory = false
    }
    private mutating func end(_ channel: Int, _ interrupts: inout UInt32) {
        if channels[channel].next == channels[channel].limit {
            channels[channel].status |= 0x0800_0000
            if channels[channel].chained { channels[channel].chain() }
            else { channels[channel].status &= ~0x0100_0000 }
        }
        if channels[channel].complete { interrupts |= Self.lines[channel] }
    }
    private func index(_ address: UInt32, count: Int, capacity: Int) -> Int? {
        guard address >= Self.ramBase else { return nil }
        let start = Int(address - Self.ramBase)
        guard start <= capacity, count <= capacity - start else { return nil }
        return start
    }
    private func available(_ address: UInt32, capacity: Int) -> Int {
        guard let start = index(address, count: 0, capacity: capacity) else { return 0 }
        return capacity - start
    }
    public mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        if soundOutstanding {
            soundOutstanding = false
            if channels[1].enabled { end(1, &interrupts) }
        }
        guard channels[1].enabled else { return 0..<0 }
        channels[1].next &= ~3
        channels[1].limit &= ~3
        guard channels[1].next < channels[1].limit else { return 0..<0 }
        let count = min(Int(channels[1].limit - channels[1].next), 2048)
        guard let start = index(channels[1].next, count: count, capacity: ram.count) else {
            channels[1].fault()
            return 0..<0
        }
        channels[1].next += UInt32(count)
        soundOutstanding = true
        return start..<(start + count)
    }
    public var dspReady: Bool { mutating get { channels[6].enabled && channels[6].next < channels[6].limit } }
    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8], interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool) {
        guard dspReady else { return (0, false) }
        guard let start = index(channels[6].next, count: 1, capacity: ram.count) else { channels[6].fault(); return (0, false) }
        let result: UInt8
        if toMemory { ram[start] = byte; result = 0; stored(at: start, count: 1) } else { result = ram[start] }
        channels[6].next += 1
        let last = channels[6].next == channels[6].limit
        if last { end(6, &interrupts) }
        return (result, last)
    }
    public var sccTransmitReady: Bool { mutating get { channels[5].enabled && !sccToMemory && channels[5].next < channels[5].limit } }
    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
        guard sccTransmitReady else { return nil }
        guard let start = index(channels[5].next, count: 1, capacity: ram.count) else { channels[5].fault(); return nil }
        let result = ram[start]
        channels[5].next += 1
        end(5, &interrupts)
        return result
    }
    public mutating func videoRetrace(interrupts: inout UInt32) {
        if channels[9].limit == 0xEA { channels[9].status |= 0x0800_0000; interrupts |= Self.lines[9] }
    }
    private mutating func finishEthernet(_ channel: Int, fault: Bool, interrupts: inout UInt32) {
        channels[channel].status |= 0x0800_0000
        if fault { channels[channel].fault() }
        else if channels[channel].chained {
            channels[channel].chain()
            if turbo { channels[channel].saved[0] = channels[channel].next }
        } else { channels[channel].status &= ~0x0100_0000 }
        interrupts |= Self.lines[channel]
    }
    public var txFault: Bool { channels[7].status & 0x1000_0000 != 0 }
    public var rxArmed: Bool { channels[8].enabled && channels[8].chained }
    public var rxLimit: UInt32 { channels[8].saved[1] }
    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        guard channels[7].enabled else { return nil }
        let rawLimit = channels[7].limit
        let limit = rawLimit & 0x3FFF_FFFF
        let start = channels[7].next
        if buffer.isEmpty { channels[7].saved[0] = start }
        let wanted = limit >= start ? Int(limit - start) : 0
        let copied = min(wanted, available(start, capacity: ram.count), max(0, 65536 - buffer.count))
        if copied > 0 {
            let offset = Int(start - Self.ramBase)
            buffer.append(contentsOf: ram[offset..<(offset + copied)])
        }
        channels[7].next += UInt32(copied)
        let fault = limit < start || copied != wanted
        finishEthernet(7, fault: fault, interrupts: &interrupts)
        return !fault && rawLimit & 0x8000_0000 != 0
    }
    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channels[8].enabled else { return }
        let start = channels[8].next, limit = channels[8].limit
        guard (start | limit) & 15 == 0 else { throw Unsupported.unalignedEthernetReceive }
        let chained = channels[8].chained
        if position == 0 { channels[8].saved[0] = start }
        let wanted = min(limit >= start ? Int(limit - start) : 0, packet.count - position)
        let copied = min(wanted, available(start, capacity: ram.count))
        if copied > 0 {
            let offset = Int(start - Self.ramBase)
            ram.replaceSubrange(offset..<(offset + copied), with: packet[position..<(position + copied)])
            stored(at: offset, count: copied)
        }
        position += copied
        channels[8].next += UInt32(copied)
        let fault = limit < start || copied != wanted
        if !fault && position == packet.count {
            let end = channels[8].next
            channels[8].saved[1] = end
            if turbo {
                rxNibble = UInt8(end & 15)
                if !chained { channels[8].next = min(limit, (end & ~15) + 16) }
            }
            if endOfChain { channels[8].next |= 0x4000_0000 }
        }
        finishEthernet(8, fault: fault, interrupts: &interrupts)
    }
    public mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws {
        guard channels[2].enabled else { return }
        guard channels[2].next & 3 == 0, channels[2].limit & 15 == 0 else { throw Unsupported.unalignedOptical }
        transfer: while channels[2].next < channels[2].limit {
            while !optical.ready && optical.count < 16 && channels[2].next < channels[2].limit {
                guard let start = index(channels[2].next, count: 4, capacity: ram.count) else { channels[2].fault(); break transfer }
                optical.appendWord(ram, at: start)
                channels[2].next += 4
            }
            if !optical.ready {
                guard optical.count == 16 else { break }
                optical.ready = true
            }
            while !optical.isEmpty && buffer.size < buffer.limit {
                buffer.data[buffer.size] = optical.removeFirst()
                buffer.size += 1
            }
            if !optical.isEmpty { break }
            optical.restart(offset: 0)
        }
        end(2, &interrupts)
    }
    public mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channels[2].enabled else { return }
        guard channels[2].next & 3 == 0, channels[2].limit & 15 == 0 else { throw Unsupported.unalignedOptical }
        transfer: while channels[2].next <= channels[2].limit {
            while !optical.ready && optical.count < 16 && buffer.size > 0 {
                optical.append(buffer.data[buffer.limit - buffer.size])
                buffer.size -= 1
            }
            if !optical.ready {
                guard optical.count == 16 else { break }
                optical.ready = true
            }
            while optical.count >= 4 && channels[2].next < channels[2].limit {
                guard let start = index(channels[2].next, count: 4, capacity: ram.count) else { channels[2].fault(); break transfer }
                optical.moveWord(into: &ram, at: start)
                stored(at: start, count: 4)
                channels[2].next += 4
            }
            if !optical.isEmpty { break }
            optical.restart(offset: 0)
        }
        end(2, &interrupts)
    }
    private func checkSCSI() throws {
        guard channels[0].next & 3 == 0, channels[0].limit & 15 == 0 else { throw Unsupported.unalignedSCSI }
    }
    private mutating func storeSCSI(ram: inout [UInt8], interrupts: inout UInt32) {
        while scsi.count >= 4 && channels[0].next < channels[0].limit {
            guard let start = index(channels[0].next, count: 4, capacity: ram.count) else {
                channels[0].fault()
                end(0, &interrupts)
                return
            }
            scsi.moveWord(into: &ram, at: start)
            stored(at: start, count: 4)
            channels[0].next += 4
        }
    }
    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard channels[0].enabled && scsi.toMemory else { return false }
        try checkSCSI()
        var anyFilled = false
        for _ in 0..<max(0, scsiBurstsPerService) {
            var filled = false
            if !scsi.ready {
                while scsi.fill < 16, let byte = nextByte() { scsi.append(byte) }
                if scsi.fill == 16 { scsi.ready = true; filled = true; anyFilled = true }
            }
            if scsi.ready { storeSCSI(ram: &ram, interrupts: &interrupts); scsi.settleIfEmpty() }
            let reached = channels[0].next == channels[0].limit
            end(0, &interrupts)
            guard filled && !reached && scsi.isEmpty && channels[0].enabled && scsi.toMemory else { break }
            try checkSCSI()
        }
        return anyFilled
    }
    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard channels[0].enabled else { return false }
        try checkSCSI()
        var anyFilled = false
        for _ in 0..<max(0, scsiBurstsPerService) {
            var filled = false
            if !scsi.ready {
                while channels[0].next < channels[0].limit && scsi.fill < 16 {
                    guard let start = index(channels[0].next, count: 4, capacity: ram.count) else { channels[0].fault(); break }
                    scsi.appendWord(ram, at: start)
                    channels[0].next += 4
                }
                if scsi.fill == 16 { scsi.ready = true; filled = true; anyFilled = true }
            }
            if scsi.ready {
                while let byte = scsi.first, accept(byte) { _ = scsi.removeFirst() }
                scsi.settleIfEmpty()
            }
            let reached = channels[0].next == channels[0].limit
            end(0, &interrupts)
            guard filled && !reached && scsi.isEmpty && channels[0].enabled else { break }
        }
        return anyFilled
    }
    public var scsiIdle: Bool { mutating get {
        !channels[0].enabled || (scsi.isEmpty && !scsi.ready && !channels[0].complete && channels[0].next != channels[0].limit && channels[0].next & 3 == 0 && channels[0].limit & 15 == 0)
    } }
    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channels[0].enabled && scsi.toMemory else { return }
        if turbo {
            for _ in 0..<16 {
                guard channels[0].next < channels[0].limit else { break }
                guard let start = index(channels[0].next, count: 1, capacity: ram.count) else { channels[0].fault(); break }
                ram[start] = scsi.isEmpty ? 0 : scsi.removeFirst()
                stored(at: start, count: 1)
                channels[0].next += 1
            }
        } else {
            try checkSCSI()
            guard channels[0].next < channels[0].limit else { return }
            scsi.pad(to: 4)
            if let start = index(channels[0].next, count: 4, capacity: ram.count) {
                scsi.moveWord(into: &ram, at: start)
                stored(at: start, count: 4)
                channels[0].next += 4
            } else { channels[0].fault() }
        }
        scsi.settleIfEmpty()
        end(0, &interrupts)
    }
    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channels[0].enabled else { return }
        try checkSCSI()
        while channels[0].enabled {
            if !scsi.ready {
                while scsi.count < 16, let byte = nextByte() { scsi.append(byte) }
                guard scsi.count == 16 else { break }
                scsi.ready = true
            }
            storeSCSI(ram: &ram, interrupts: &interrupts)
            guard scsi.isEmpty else { break }
            scsi.ready = false
        }
        end(0, &interrupts)
    }
    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard channels[0].enabled || scsi.ready else { return }
        try checkSCSI()
        while (channels[0].enabled && channels[0].next < channels[0].limit) || scsi.ready {
            if !scsi.ready {
                while channels[0].next < channels[0].limit && scsi.count < 16 {
                    guard let start = index(channels[0].next, count: 4, capacity: ram.count) else { channels[0].fault(); break }
                    scsi.appendWord(ram, at: start)
                    channels[0].next += 4
                }
                guard scsi.count == 16 else { break }
                scsi.ready = true
            }
            while let byte = scsi.first, accept(byte) { _ = scsi.removeFirst() }
            guard scsi.isEmpty else { break }
            scsi.ready = false
        }
        end(0, &interrupts)
    }
}
