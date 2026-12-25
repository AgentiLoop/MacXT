// A SCSI-2 target with one logical unit: a disk image, a writable disk, or a CD-ROM drive.
//
// This file is the device: its medium, what each command does, and what it remembers between
// commands. CommandBlock.swift reads a command, Sense.swift says why one failed,
// ModeParameters.swift describes the medium, and RootClock.swift is a service to the guest that
// no drive offers.
//
// Manual: ANSI X3.131-1994 (SCSI-2) command set: TEST UNIT READY (00h), REQUEST SENSE (03h), FORMAT
//   UNIT (04h), READ(6) (08h), WRITE(6) (0Ah), INQUIRY (12h), MODE SENSE(6) (1Ah), START STOP UNIT
//   (1Bh), READ CAPACITY (25h), READ(10) (28h) and WRITE(10) (2Ah), read in the text kept at
//   Johannes Gutenberg University Mainz (SCSI2-08, -09, -14).
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md; MODE SENSE in CLEANROOM_SPEC.md, with the evidence in Part 6.

import EmulatorMedia
import Foundation

public struct SCSITarget {
    public enum Medium {
        case disk, cdROM
        fileprivate var blockSize: Int { self == .disk ? 512 : 2048 }
    }
    public enum ImageError: Error { case invalidSize, cannotOpen(String) }

    public struct Reply {
        public var status: UInt8
        public let data: Data
        public var dataOut = 0
        public var message: UInt8 { 0 }

        fileprivate static var good: Reply { Reply(status: 0, data: Data()) }
        fileprivate static var checkCondition: Reply { Reply(status: 2, data: Data()) }
        /// The bytes, no more of them than the initiator has room for.
        fileprivate static func giving(_ bytes: [UInt8], room: Int = .max) -> Reply {
            Reply(status: 0, data: bytes.withUnsafeBytes { Data($0.prefix(room)) })
        }
    }

    public let medium: Medium
    public let isRemovable: Bool
    /// The host's time, for `RootClock`; nil leaves what is read alone.
    public var clockTime: Int?
    /// Sees every read before the initiator does.
    public var transformRead: ((inout Data) -> Void)?

    /// The medium in the drive, for watching its activity.
    public private(set) var currentMedia: Media?
    private var sense = Sense.none
    private var wasReset = false
    /// The block the next data of a write go to.
    private var writePosition = 0
    private var rootClock = RootClock()

    public var blockSize: Int { medium.blockSize }
    public var blockCount: Int { (currentMedia?.byteCount ?? 0) / blockSize }
    public var writable: Bool { medium == .disk && currentMedia?.isWritable == true }
    public var hasMedia: Bool { currentMedia != nil }

    // MARK: Making one

    /// A read-only image read in place: nothing is loaded into memory, whatever its size.
    public init(url: URL, medium: Medium) throws {
        try self.init(fixed: Media(url: url), medium)
    }

    public init(image: Data, medium: Medium) throws {
        try self.init(fixed: Media(data: Data(Array(image))), medium)
    }

    public init(writableDisk url: URL) throws {
        guard let media = try? Media(url: url, writable: true), media.isWritable else { throw ImageError.cannotOpen(url.path) }
        try self.init(fixed: media, .disk)
    }

    public init(cdROMDrive media: Media?) throws {
        medium = .cdROM
        isRemovable = true
        if let media { try insert(media) }
    }

    /// A medium that stays: it has to be whole blocks.
    private init(fixed media: Media, _ medium: Medium) throws {
        self.medium = medium
        isRemovable = false
        guard media.byteCount % medium.blockSize == 0 else { throw ImageError.invalidSize }
        try requireAddressable(media)
        currentMedia = media
    }

    private func requireAddressable(_ media: Media) throws {
        guard (1...Int(UInt32.max)).contains(media.byteCount / blockSize) else { throw ImageError.invalidSize }
    }

    // MARK: The drive's door, and reset

    public mutating func insert(_ media: Media) throws {
        guard isRemovable else { return }
        try requireAddressable(media)
        // A CD whose Apple partition map counts sectors, not blocks, is shown with a map in blocks (AppleCDLayout).
        currentMedia = media.blockAlignedAppleMap() ?? media
        sense = .none
        rootClock.forget()
    }

    public mutating func eject() {
        guard isRemovable else { return }
        currentMedia = nil
        rootClock.forget()
    }

    public mutating func reset() {
        sense = .none
        wasReset = true
    }

    // MARK: Commands

    public mutating func execute(_ cdb: [UInt8]) -> Reply {
        do throws(Sense) {
            return try perform(CommandBlock(cdb))
        } catch {
            sense = error
            return .checkCondition
        }
    }

    private mutating func perform(_ command: CommandBlock) throws(Sense) -> Reply {
        if !command.operation.isAlwaysAnswered {
            if command.unit != 0 { throw .absentUnit }
            // The first command after a reset is told of it, and does nothing else.
            if wasReset {
                wasReset = false
                throw .wasReset
            }
        }
        switch command.operation {
        case .read6, .read10: return try read(command)
        case .write6, .write10: return try beginWrite(command)
        default: try command.requireReservedBitsClear()
        }
        switch command.operation {
        case .testUnitReady: _ = try readyMedia()
        case .requestSense: return requestSense(command)
        case .inquiry: return .giving(identity(unit: command.unit), room: Int(command[4]))
        case .modeSense:
            let parameters = ModeParameters(blockSize: blockSize, blockCount: blockCount, isDisk: medium == .disk, isWritable: writable)
            return .giving(try parameters.answer(to: command), room: Int(command[4]))
        case .readCapacity:
            _ = try readyMedia()
            var capacity: [UInt8] = []
            capacity.append(bigEndian: blockCount - 1, bytes: 4)
            capacity.append(bigEndian: blockSize, bytes: 4)
            return .giving(capacity)
        case .formatUnit: if !writable { throw .writeProtected }
        case .startStopUnit:
            // Bit 1, load or eject, is for a drive with a door; without bit 0, start, it ejects.
            let ejects = command[4] & 2 != 0
            if ejects && !isRemovable { throw .invalidField }
            if ejects && command[4] & 1 == 0 { eject() }
        case .read6, .read10, .write6, .write10: break
        }
        return .good
    }

    private func readyMedia() throws(Sense) -> Media {
        guard let currentMedia else { throw .notReady }
        return currentMedia
    }

    /// Hands over what was kept of the last failure, and forgets it. A unit that is not there has
    /// a sense of its own, and leaves this one's alone.
    private mutating func requestSense(_ command: CommandBlock) -> Reply {
        // Room for none is none: SCSI-2, 7.2.6. (Four bytes are what 8.2.1 asks of a target that has
        // been changed back to SCSI-1, which this one cannot be.)
        let room = Int(command[4])
        guard command.unit == 0 else { return .giving(Sense.absentUnit.report, room: room) }
        defer { sense = .none; wasReset = false }
        return .giving(sense.report, room: room)
    }

    /// INQUIRY's answer. ANSI version 2 and response data format 2: SCSI-2 (8.2.5), as the mode
    /// pages are.
    private func identity(unit: UInt8) -> [UInt8] {
        let isCD = medium == .cdROM
        let product = isRemovable ? "CD-ROM DRIVE    " : writable ? "HARD DISK       " : "READ ONLY IMAGE "
        return [unit != 0 ? 0x7F : isCD ? 5 : 0, isCD ? 0x80 : 0, 2, 2, 31, 0, 0, 0] + "MacXT   \(product)0001".utf8
    }

    // MARK: Blocks

    private mutating func read(_ command: CommandBlock) throws(Sense) -> Reply {
        let media = try readyMedia()
        guard let blocks = try blocks(of: command) else { return .good }
        let offset = blocks.lowerBound * blockSize
        guard var data = media.read(offset..<(blocks.upperBound * blockSize)) else { throw .unreadable(blocks.lowerBound) }
        transformRead?(&data)
        if let clockTime { rootClock.adjust(&data, readFrom: offset, of: media, to: clockTime) }
        return Reply(status: 0, data: data)
    }

    /// The data follow through `write`.
    private mutating func beginWrite(_ command: CommandBlock) throws(Sense) -> Reply {
        _ = try readyMedia()
        if !writable { throw .writeProtected }
        guard let blocks = try blocks(of: command) else { return .good }
        writePosition = blocks.lowerBound
        return Reply(status: 0, data: Data(), dataOut: blocks.count * blockSize)
    }

    /// The blocks a read or write names, all of them on the medium; nil if it names none.
    private func blocks(of command: CommandBlock) throws(Sense) -> Range<Int>? {
        try command.requireReservedBitsClear()
        let (address, count) = command.extent
        if count == 0 { return nil }
        guard address + count <= blockCount else { throw .outOfRange(max(address, blockCount)) }
        return address..<(address + count)
    }

    /// One or more whole blocks of a WRITE's data, at the next position, in one host write.
    public mutating func write(_ wholeBlocks: [UInt8]) -> Bool {
        let offset = writePosition * blockSize
        guard writable, let currentMedia, currentMedia.write(wholeBlocks, at: offset) else {
            sense = .unwritable(writePosition)
            return false
        }
        rootClock.noteWrite(at: offset)
        writePosition += wholeBlocks.count / blockSize
        return true
    }
}
