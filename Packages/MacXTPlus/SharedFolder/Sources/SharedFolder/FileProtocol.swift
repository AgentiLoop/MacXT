// The two programs a NeXT mounts a folder with, NFS version 2 and its mount protocol, over a FileTree.
// From CLEANROOM_SPEC.md, sections 5 and 6.
// Manual: RFC 1094 (NFS version 2; appendix A the mount protocol).

import Darwin
import Foundation

private typealias RemoteCall = SharedFolder.Call

/// Answers calls, one after the other.
final class FileProtocol {
    static let handleLength = 32, largestTransfer = 8192
    /// NEXTSTEP counts a file's bytes in a signed 32 bits (its off_t), so sizes and free space stop
    /// at 2 GB, as in MacXT2.
    static let mostBytes = 0x7FFF_FFFF
    /// Procedures of NFS that change the folder.
    static let changing: Set<UInt32> = [2, 8, 9, 10, 11, 12, 13, 14, 15]
    private static let mark = Array("MacXTsf1".utf8)

    /// Arguments that are no arguments.
    private struct Garbage: Error {}

    var tree: FileTree?
    var isReadOnly = false

    // MARK: Mounting

    func mount(_ call: SharedFolder.Call) -> SharedFolder.Answer {
        var input = XDRReader(call.arguments)
        let out = XDRWriter()
        switch call.procedure {
        case 0, 3, 4: break                                 // NULL, UMNT, UMNTALL: nothing is noted down
        case 1:                                             // MNT
            guard let path = input.opaque() else { return .garbage }
            guard tree != nil, path.elementsEqual(SharedFolder.path.utf8) else { return .result(out.long(Int(ENOENT)).bytes) }
            out.long(0).raw(Self.handle(.root))
        case 2: out.long(0)                                 // DUMP: an empty list
        case 5, 6:                                          // EXPORT and EXPORTALL (pre2 compatibility)
            if tree != nil { out.long(1).string(SharedFolder.path).long(0) }
            out.long(0)
        default: return .noSuchProcedure
        }
        return .result(out.bytes)
    }

    // MARK: Files

    func files(_ call: SharedFolder.Call) -> SharedFolder.Answer {
        guard call.procedure <= 17 else { return .noSuchProcedure }
        if [0, 3, 7].contains(call.procedure) { return .result([]) }        // NULL, and two that were never used
        let out = XDRWriter().long(0)
        do {
            guard let tree else { throw FileError(ESTALE) }
            var input = XDRReader(call.arguments)
            let key = try Self.key(&input)
            if isReadOnly, Self.changing.contains(call.procedure) { throw FileError(EROFS) }
            try perform(call, tree, key, &input, out)
            return .result(out.bytes)
        } catch let error as FileError {
            return .result(XDRWriter().long(Int(Self.status(error))).bytes)
        } catch is Garbage {
            return .garbage
        } catch {
            return .result(XDRWriter().long(Int(EIO)).bytes)
        }
    }

    private func perform(_ call: RemoteCall, _ tree: FileTree, _ key: FileKey, _ input: inout XDRReader, _ out: XDRWriter) throws {
        func about(_ key: FileKey) throws { try attributes(key, tree, call, out) }
        func file(_ key: FileKey) throws { out.raw(Self.handle(key)); try about(key) }
        switch call.procedure {
        case 1:                                                             // GETATTR
            try about(key)
        case 2:                                                             // SETATTR
            try tree.change(key, try Self.changes(&input))
            try about(key)
        case 4:                                                             // LOOKUP
            try file(try tree.lookUp(try Self.name(&input), in: key))
        case 5:                                                             // READLINK
            out.opaque(try tree.linkText(key))
        case 6:                                                             // READ
            guard let offset = input.long(), let count = input.long() else { throw Garbage() }
            let bytes = try tree.read(key, at: Int(offset), count: min(Int(count), Self.largestTransfer))
            try about(key)
            out.opaque(bytes)
        case 8:                                                             // WRITE
            guard input.long() != nil, let offset = input.long(), input.long() != nil,
                  let bytes = input.opaque(limit: Self.largestTransfer) else { throw Garbage() }
            guard Int(offset) + bytes.count <= Self.mostBytes else { throw FileError(EFBIG) }
            try tree.write(key, at: Int(offset), bytes)
            try about(key)
        case 9:                                                             // CREATE
            let name = try Self.name(&input), changes = try Self.changes(&input)
            // Devices and pipes are asked for by their type's bits.
            if let type = changes.mode.map({ $0 & S_IFMT }), type != 0, type != S_IFREG { throw FileError(EACCES) }
            try file(try tree.makeFile(name, in: key, changes))
        case 10:                                                            // REMOVE
            try tree.remove(try Self.name(&input), from: key)
        case 11:                                                            // RENAME
            let name = try Self.name(&input), folder = try Self.key(&input)
            try tree.rename(name, in: key, to: try Self.name(&input), in: folder)
        case 12:                                                            // LINK
            let folder = try Self.key(&input)
            try tree.addName(try Self.name(&input), in: folder, to: key)
        case 13:                                                            // SYMLINK
            let name = try Self.name(&input)
            guard let text = input.opaque() else { throw Garbage() }
            try tree.makeLink(name, in: key, to: text)
        case 14:                                                            // MKDIR
            let name = try Self.name(&input)
            try file(try tree.makeFolder(name, in: key, try Self.changes(&input)))
        case 15:                                                            // RMDIR
            try tree.removeFolder(try Self.name(&input), from: key)
        case 16:                                                            // READDIR
            guard let cookie = input.long(), let count = input.long() else { throw Garbage() }
            list(try tree.entries(of: key), of: tree, after: cookie, bytes: min(Int(count), Self.largestTransfer), out)
        default:                                                            // STATFS
            let (total, free) = try tree.space(), block = Self.largestTransfer
            out.long(block).long(block)
            for bytes in [total, free, free] { out.long(min(bytes, Self.mostBytes) / block) }
        }
    }

    /// As many entries as fit behind the one a reader got to. An entry's place is 1 and 2 for "." and
    /// "..", and for the others their file's number and 2: files have their numbers in the order they
    /// were first met, and the list is in that order.
    private func list(_ entries: [FileTree.Entry], of tree: FileTree, after cookie: UInt32, bytes limit: Int, _ out: XDRWriter) {
        let numbers = entries.map { tree.guestNumber($0.key) }
        func place(_ index: Int) -> UInt32 { index < 2 ? UInt32(index + 1) : numbers[index] + 2 }
        func size(_ index: Int) -> Int { 16 + (entries[index].name.count + 3) & ~3 }
        var low = 0, high = entries.count
        while low < high { let middle = (low + high) / 2; if place(middle) <= cookie { low = middle + 1 } else { high = middle } }
        var used = 12                                       // the status, the list's end and whether that is all
        while low < entries.count, used + size(low) <= limit {
            out.long(1).long(numbers[low]).opaque(entries[low].name).long(place(low))
            (used, low) = (used + size(low), low + 1)
        }
        out.long(0).long(low == entries.count ? 1 : 0)
    }

    // MARK: Arguments and results

    static func handle(_ key: FileKey) -> [UInt8] {
        XDRWriter().raw(mark).long(UInt32(key.volume >> 32)).long(UInt32(truncatingIfNeeded: key.volume))
            .long(UInt32(key.number >> 32)).long(UInt32(truncatingIfNeeded: key.number)).long(key.born).long(0).bytes
    }

    private static func key(_ input: inout XDRReader) throws -> FileKey {
        guard let bytes = input.fixed(handleLength) else { throw Garbage() }
        guard bytes.starts(with: mark) else { throw FileError(ESTALE) }
        var fields = XDRReader(bytes.dropFirst(mark.count))
        func double() -> UInt64 { UInt64(fields.long()!) << 32 | UInt64(fields.long()!) }
        return FileKey(volume: double(), number: double(), born: fields.long()!)
    }

    private static func name(_ input: inout XDRReader) throws -> ArraySlice<UInt8> {
        guard let name = input.opaque() else { throw Garbage() }
        return name
    }

    /// The attributes to be set: mode, user, group, size, two times. All ones, 32 of them: as it is
    /// (RFC 1094, 2.3.6; NEXTSTEP 3.3 and OPENSTEP 4.2 were seen to send just that for what chmod,
    /// chgrp, cp -p and a file's making leave alone). The user and group are the NeXT's and mean
    /// nothing here; that they were not taken is not said.
    private static func changes(_ input: inout XDRReader) throws -> FileTree.Changes {
        var values: [UInt32?] = []
        for _ in 0..<8 {
            guard let value = input.long() else { throw Garbage() }
            values.append(value == .max ? nil : value)
        }
        func time(_ index: Int) -> timespec? {
            values[index].map { seconds in
                // A million microseconds: "now".
                guard let micro = values[index + 1], micro != 1_000_000 else { return timespec(tv_sec: values[index + 1] == nil ? Int(seconds) : 0, tv_nsec: values[index + 1] == nil ? 0 : Int(UTIME_NOW)) }
                return timespec(tv_sec: Int(seconds), tv_nsec: Int(min(micro, 999_999)) * 1000)
            }
        }
        return .init(mode: values[0].map { mode_t(truncatingIfNeeded: $0) }, size: values[3].map { Int($0) }, accessed: time(4), modified: time(6))
    }

    private func attributes(_ key: FileKey, _ tree: FileTree, _ call: RemoteCall, _ out: XDRWriter) throws {
        let (path, about) = try tree.find(key)
        let type = about.st_mode & S_IFMT
        let kind = switch type {
        case S_IFREG: 1
        case S_IFDIR: 2
        case S_IFBLK: 3
        case S_IFCHR: 4
        case S_IFLNK: 5
        default: 0
        }
        // Whoever uses the NeXT is the Mac's user here: what that may do, all may, and whoever asks is the owner.
        var may = about.st_mode >> 6 & 7
        if about.st_uid != geteuid() { may = [R_OK, W_OK, X_OK].reduce(0) { $0 | (access(path, $1) == 0 ? mode_t($1) : 0) } }
        if isReadOnly { may &= ~2 }
        if type == S_IFLNK { may = 7 }
        let size = min(Int(about.st_size), Self.mostBytes)
        out.long(kind).long(Int(type | may * 0o111)).long(Int(about.st_nlink)).long(call.user).long(call.group)
        out.long(size).long(Self.largestTransfer).long(0).long(min(Int(about.st_blocks), Self.mostBytes)).long(1).long(tree.guestNumber(key))
        for time in [about.st_atimespec, about.st_mtimespec, about.st_ctimespec] {
            out.long(UInt32(clamping: time.tv_sec)).long(time.tv_nsec / 1000)
        }
    }

    /// The protocol's numbers are those of 4.3BSD, of which the Mac still has the same.
    private static func status(_ error: FileError) -> Int32 {
        switch error.number {
        case EPERM, ENOENT, EIO, ENXIO, EACCES, EEXIST, ENODEV, ENOTDIR, EISDIR, EFBIG, ENOSPC, EROFS, ENAMETOOLONG, ENOTEMPTY, EDQUOT, ESTALE: error.number
        case ELOOP: EACCES
        default: EIO
        }
    }
}
