// The shared folder as the Mac has it: files by keys that last, and what can be done to them.
// From CLEANROOM_SPEC.md, sections 2 and 4.
// Manual: macOS: fsgetpath(2), rename(2), utimensat(2) and their kind.

import Darwin
import Foundation

@_silgen_name("fsgetpath")
private func fsgetpath(_ buffer: UnsafeMutablePointer<CChar>, _ size: Int, _ volume: UnsafePointer<fsid_t>, _ number: UInt64) -> Int

/// An error number of the system's.
struct FileError: Error, Equatable {
    let number: Int32
    init(_ number: Int32) { self.number = number }
    static var last: FileError { FileError(errno) }

    static func check(_ result: Int32) throws { if result != 0 { throw last } }
}

/// What a file is known by for as long as it exists, whatever it is called and wherever in the folder it
/// lies: its volume, its number there, and when it was made, should the number be used again.
struct FileKey: Hashable {
    var volume: UInt64, number: UInt64, born: UInt32

    /// The shared folder itself, whichever that is.
    static let root = FileKey(volume: 0, number: 0, born: 0)
    /// The "volume" of files whose volume cannot find a file by its number.
    static let table = UInt64.max

}

/// A file kept open. Closing is left to the last reference, so that a descriptor lent to a system
/// call is not closed under it.
private final class KeptFile {
    let descriptor: Int32
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }
}

/// One folder of the Mac and all in it. Symbolic links are never followed, so nothing else can be
/// reached. For one thread at a time.
final class FileTree {
    let root: String
    /// For volumes without lasting numbers (exFAT): the places files were seen in.
    private struct Place: Hashable { var folder: FileKey, name: String }
    private var places: [UInt64: Place] = [:], numbers: [Place: UInt64] = [:]
    /// The names in a folder, as read when it was last changed.
    private struct Listing { let folder: FileKey, changed: timespec, entries: [Entry] }
    private var listings: [Listing] = []
    private static let keptListings = 8
    /// Keys of an earlier run are not to be mistaken for this one's.
    private let run = UInt32.random(in: 1 ... .max)
    private var volumes: [dev_t: UInt64?] = [:]
    /// What the guest has for a file's number, 32 bits: files are numbered from 1 on in the order
    /// they are first met, the shared folder first, as in MacXT2. A file is the same whenever made.
    private struct Identity: Hashable { let volume: UInt64, number: UInt64 }
    private var guestNumbers: [Identity: UInt32] = [Identity(volume: FileKey.root.volume, number: FileKey.root.number): 1]
    /// Files kept open for writing, the latest last. One made without permission to write can
    /// still be filled, as the program that made it expects (MacXT2; RFC 1094, 3.3 "Permission
    /// Issues": a server is to let the owner get at a file whatever its permissions).
    private var filesOpenForWriting: [(key: FileKey, file: KeptFile)] = []
    private static let mostFilesOpenForWriting = 32

    struct Entry { let key: FileKey, name: [UInt8] }

    /// The guest's number for a file.
    func guestNumber(_ key: FileKey) -> UInt32 {
        let identity = Identity(volume: key.volume, number: key.number)
        if let number = guestNumbers[identity] { return number }
        let number = UInt32(guestNumbers.count + 1)
        guestNumbers[identity] = number
        return number
    }

    /// nil: there is no such folder now.
    init?(_ folder: String) {
        guard let resolved = realpath(folder, nil) else { return nil }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard let about = try? Self.look(path), about.st_mode & S_IFMT == S_IFDIR else { return nil }
        // Written as the system writes it when asked for a number.
        var root = path
        if let volume = Self.volume(of: path), let same = Self.path(volume, about.st_ino) { root = same }
        self.root = root
    }

    // MARK: Keys and paths

    static func look(_ path: String) throws -> stat {
        var about = stat()
        try FileError.check(lstat(path, &about))
        return about
    }

    private static func volume(of path: String) -> UInt64? {
        var about = statfs()
        guard statfs(path, &about) == 0 else { return nil }
        return UInt64(UInt32(bitPattern: about.f_fsid.val.0)) << 32 | UInt64(UInt32(bitPattern: about.f_fsid.val.1))
    }

    private static func path(_ volume: UInt64, _ number: UInt64) -> String? {
        var id = fsid_t(val: (Int32(bitPattern: UInt32(volume >> 32)), Int32(bitPattern: UInt32(truncatingIfNeeded: volume))))
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(PATH_MAX) + 1) { buffer in
            let length = fsgetpath(buffer.baseAddress!, Int(PATH_MAX), &id, number)
            guard length > 0 else { return nil }
            buffer[min(length, Int(PATH_MAX))] = 0
            return String(cString: buffer.baseAddress!)
        }
    }

    private static func born(_ about: stat) -> UInt32 { UInt32(truncatingIfNeeded: about.st_birthtimespec.tv_sec) }

    private func child(_ path: String, _ name: String) -> String { path.hasSuffix("/") ? path + name : path + "/" + name }

    /// Where a file is now.
    func path(_ key: FileKey) throws -> String {
        if key == .root { return root }
        if key.volume == FileKey.table {
            guard key.born == run, let place = places[key.number] else { throw FileError(ESTALE) }
            return child(try path(place.folder), place.name)
        }
        guard let path = Self.path(key.volume, key.number), path.hasPrefix(child(root, "")) else { throw FileError(ESTALE) }
        return path
    }

    /// A file and what the Mac knows of it.
    func find(_ key: FileKey) throws -> (path: String, about: stat) {
        let path = try path(key)
        guard let about = try? Self.look(path), key == .root || key.volume == FileKey.table || Self.born(about) == key.born else { throw FileError(ESTALE) }
        return (path, about)
    }

    private func folder(_ key: FileKey) throws -> String {
        let (path, about) = try find(key)
        guard about.st_mode & S_IFMT == S_IFDIR else { throw FileError(ENOTDIR) }
        return path
    }

    /// The key of what `folder` has by `name`.
    private func key(_ folder: FileKey, _ name: String, _ path: String, _ about: stat) -> FileKey {
        let volume = volumes[about.st_dev] ?? {
            let volume = Self.volume(of: about.st_mode & S_IFMT == S_IFDIR ? path : (path as NSString).deletingLastPathComponent)
                .flatMap { Self.path($0, about.st_ino) == nil ? nil : $0 }
            volumes[about.st_dev] = .some(volume)
            return volume
        }()
        if let volume { return FileKey(volume: volume, number: about.st_ino, born: Self.born(about)) }
        let place = Place(folder: folder, name: name)
        let number = numbers[place] ?? UInt64(places.count + 3)
        (numbers[place], places[number]) = (number, place)
        return FileKey(volume: FileKey.table, number: number, born: run)
    }

    // MARK: Names

    /// The name on the Mac of what the guest calls `name`, and its place; nil about: there is none.
    private func locate(_ name: ArraySlice<UInt8>, in folder: String) throws -> (name: String, path: String, about: stat?) {
        guard name.count <= GuestName.longest else { throw FileError(ENAMETOOLONG) }
        let names = GuestName.names(name)
        guard let first = names.first, first != ".", first != ".." else { throw FileError(EACCES) }
        for name in names {
            do { return (name, child(folder, name), try Self.look(child(folder, name))) } catch let error as FileError where error.number == ENOENT {}
        }
        return (first, child(folder, first), nil)
    }

    private func existing(_ name: ArraySlice<UInt8>, in folder: String) throws -> (name: String, path: String, about: stat) {
        let found = try locate(name, in: folder)
        guard let about = found.about else { throw FileError(ENOENT) }
        return (found.name, found.path, about)
    }

    private func absent(_ name: ArraySlice<UInt8>, in folder: String) throws -> (name: String, path: String) {
        let found = try locate(name, in: folder)
        guard found.about == nil else { throw FileError(EEXIST) }
        return (found.name, found.path)
    }

    func lookUp(_ name: ArraySlice<UInt8>, in folder: FileKey) throws -> FileKey {
        let path = try self.folder(folder)
        if name.elementsEqual(".".utf8) { return folder }
        if name.elementsEqual("..".utf8) { return try parent(of: folder, path) }
        let found = try existing(name, in: path)
        return key(folder, found.name, found.path, found.about)
    }

    private func parent(of folder: FileKey, _ path: String) throws -> FileKey {
        if folder == .root { return .root }
        if folder.volume == FileKey.table { return places[folder.number]?.folder ?? .root }
        let above = (path as NSString).deletingLastPathComponent
        return above == root ? .root : key(.root, "", above, try Self.look(above))
    }

    /// What is in a folder, "." and ".." first, then by number: so whoever reads on after files came or
    /// went goes on in the right place.
    func entries(of folder: FileKey) throws -> [Entry] {
        let path = try self.folder(folder), changed = try Self.look(path).st_mtimespec
        if let kept = listings.first(where: { $0.folder == folder && $0.changed.tv_sec == changed.tv_sec && $0.changed.tv_nsec == changed.tv_nsec }) { return kept.entries }
        guard let stream = opendir(path) else { throw FileError.last }
        defer { closedir(stream) }
        var entries: [Entry] = []
        let (volume, volumeKnown) = (try? Self.look(path)).map { (volumes[$0.st_dev] ?? nil, volumes[$0.st_dev] != nil) } ?? (nil, false)
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            guard name != ".", name != "..", !GuestName.isHousekeeping(name) else { continue }
            let shown = GuestName.bytes(name)
            guard shown.count <= GuestName.longest else { continue }
            if volumeKnown, let volume {
                entries.append(Entry(key: FileKey(volume: volume, number: entry.pointee.d_ino, born: 0), name: shown))
            } else if let about = try? Self.look(child(path, name)) {
                entries.append(Entry(key: key(folder, name, child(path, name), about), name: shown))
            }
        }
        let numbered = entries.map { (entry: $0, number: guestNumber($0.key)) }.sorted { $0.number < $1.number }
        entries = numbered.map(\.entry)
        entries.insert(contentsOf: [Entry(key: folder, name: [0x2E]), Entry(key: try parent(of: folder, path), name: [0x2E, 0x2E])], at: 0)
        listings.removeAll { $0.folder == folder }
        if listings.count >= Self.keptListings { listings.removeFirst() }
        listings.append(Listing(folder: folder, changed: changed, entries: entries))
        return entries
    }

    // MARK: Files

    private func regularFile(_ key: FileKey) throws -> String {
        let (path, about) = try find(key)
        switch about.st_mode & S_IFMT {
        case S_IFREG: return path
        case S_IFDIR: throw FileError(EISDIR)
        default: throw FileError(EACCES)
        }
    }

    private func keepOpen(_ file: KeptFile, for key: FileKey) {
        filesOpenForWriting.removeAll { $0.key == key }
        if filesOpenForWriting.count >= Self.mostFilesOpenForWriting { filesOpenForWriting.removeFirst() }
        filesOpenForWriting.append((key, file))
    }

    private func letGo(of key: FileKey) { filesOpenForWriting.removeAll { $0.key == key } }

    /// The file open for writing: as it was kept, or opened now and kept.
    private func fileForWriting(_ key: FileKey) throws -> KeptFile {
        let path = try regularFile(key)
        if let kept = filesOpenForWriting.first(where: { $0.key == key })?.file { return kept }
        let descriptor = Darwin.open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw FileError.last }
        let file = KeptFile(descriptor)
        keepOpen(file, for: key)
        return file
    }

    func read(_ key: FileKey, at offset: Int, count: Int) throws -> [UInt8] {
        let path = try regularFile(key)
        let file: KeptFile
        if let kept = filesOpenForWriting.first(where: { $0.key == key })?.file {
            file = kept
        } else {
            let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw FileError.last }
            file = KeptFile(descriptor)
        }
        return try withExtendedLifetime(file) {
            var result = 0
            let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
                result = count == 0 ? 0 : pread(file.descriptor, buffer.baseAddress, count, off_t(offset))
                filled = max(0, result)
            }
            guard result >= 0 else { throw FileError.last }
            return bytes
        }
    }

    func write(_ key: FileKey, at offset: Int, _ bytes: ArraySlice<UInt8>) throws {
        let file = try fileForWriting(key)
        try withExtendedLifetime(file) {
            var done = 0
            while done < bytes.count {
                let count = bytes.withUnsafeBytes { pwrite(file.descriptor, $0.baseAddress! + done, $0.count - done, off_t(offset + done)) }
                guard count > 0 else { throw count < 0 ? FileError.last : FileError(EIO) }
                done += count
            }
        }
    }

    struct Changes {
        var mode: mode_t?, size: Int?
        var accessed: timespec?, modified: timespec?
    }

    func change(_ key: FileKey, _ changes: Changes) throws {
        let (path, _) = try find(key)
        if let size = changes.size {
            let file = try fileForWriting(key)
            try withExtendedLifetime(file) { try FileError.check(ftruncate(file.descriptor, off_t(size))) }
        }
        if let mode = changes.mode { try FileError.check(fchmodat(AT_FDCWD, path, mode & 0o777, AT_SYMLINK_NOFOLLOW)) }
        if changes.accessed != nil || changes.modified != nil {
            let same = timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))
            let times = [changes.accessed ?? same, changes.modified ?? same]
            try FileError.check(utimensat(AT_FDCWD, path, times, AT_SYMLINK_NOFOLLOW))
        }
    }

    /// Makes an empty file, or empties one that is there if the changes say so.
    func makeFile(_ name: ArraySlice<UInt8>, in folder: FileKey, _ changes: Changes) throws -> FileKey {
        let place = try locate(name, in: try self.folder(folder))
        if let about = place.about {
            guard about.st_mode & S_IFMT == S_IFREG else { throw FileError(about.st_mode & S_IFMT == S_IFDIR ? EISDIR : EEXIST) }
            let key = key(folder, place.name, place.path, about)
            try change(key, Changes(size: changes.size))
            return key
        }
        let descriptor = Darwin.open(place.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, (changes.mode ?? 0o644) & 0o777)
        guard descriptor >= 0 else { throw FileError.last }
        let file = KeptFile(descriptor)
        let key = key(folder, place.name, place.path, try Self.look(place.path))
        keepOpen(file, for: key)
        return key
    }

    func makeFolder(_ name: ArraySlice<UInt8>, in folder: FileKey, _ changes: Changes) throws -> FileKey {
        let place = try absent(name, in: try self.folder(folder))
        try FileError.check(mkdir(place.path, (changes.mode ?? 0o755) & 0o777))
        return key(folder, place.name, place.path, try Self.look(place.path))
    }

    func makeLink(_ name: ArraySlice<UInt8>, in folder: FileKey, to text: ArraySlice<UInt8>) throws {
        let place = try absent(name, in: try self.folder(folder))
        let target = text.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { GuestName.names($0).first ?? "" }.joined(separator: "/")
        guard !target.isEmpty else { throw FileError(EINVAL) }
        try FileError.check(symlink(target, place.path))
    }

    func linkText(_ key: FileKey) throws -> [UInt8] {
        let (path, about) = try find(key)
        guard about.st_mode & S_IFMT == S_IFLNK else { throw FileError(EACCES) }
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = readlink(path, &buffer, buffer.count)
        guard length >= 0 else { throw FileError.last }
        return GuestName.bytes(String(decoding: buffer.prefix(length), as: UTF8.self))
    }

    func addName(_ name: ArraySlice<UInt8>, in folder: FileKey, to key: FileKey) throws {
        let (path, about) = try find(key)
        guard about.st_mode & S_IFMT != S_IFDIR else { throw FileError(EISDIR) }
        let place = try absent(name, in: try self.folder(folder))
        try FileError.check(linkat(AT_FDCWD, path, AT_FDCWD, place.path, 0))
    }

    func remove(_ name: ArraySlice<UInt8>, from folder: FileKey) throws {
        let found = try existing(name, in: try self.folder(folder))
        guard found.about.st_mode & S_IFMT != S_IFDIR else { throw FileError(EISDIR) }
        let key = key(folder, found.name, found.path, found.about)
        try FileError.check(unlink(found.path))
        // With its last name gone it is nobody's to write to.
        if found.about.st_nlink <= 1 { letGo(of: key) }
        forget(Place(folder: folder, name: found.name))
    }

    func removeFolder(_ name: ArraySlice<UInt8>, from folder: FileKey) throws {
        let found = try existing(name, in: try self.folder(folder))
        guard found.about.st_mode & S_IFMT == S_IFDIR else { throw FileError(ENOTDIR) }
        if rmdir(found.path) != 0 {
            // The guest sees an empty folder if only what it is not shown is left.
            guard errno == ENOTEMPTY else { throw FileError.last }
            let left = try FileManager.default.contentsOfDirectory(atPath: found.path)
            guard left.allSatisfy({ GuestName.isHousekeeping($0) && (try? Self.look(child(found.path, $0))).map { $0.st_mode & S_IFMT } == S_IFREG }) else { throw FileError(ENOTEMPTY) }
            for name in left { try FileError.check(unlink(child(found.path, name))) }
            try FileError.check(rmdir(found.path))
        }
        forget(Place(folder: folder, name: found.name))
    }

    func rename(_ name: ArraySlice<UInt8>, in folder: FileKey, to newName: ArraySlice<UInt8>, in newFolder: FileKey) throws {
        let old = try existing(name, in: try self.folder(folder)), new = try locate(newName, in: try self.folder(newFolder))
        let replaced = new.about.flatMap { $0.st_ino == old.about.st_ino ? nil : key(newFolder, new.name, new.path, $0) }
        try FileError.check(Darwin.rename(old.path, new.path))
        if let replaced { letGo(of: replaced) }
        let from = Place(folder: folder, name: old.name), to = Place(folder: newFolder, name: new.name)
        guard from != to, let number = numbers.removeValue(forKey: from) else { return }
        forget(to)
        (numbers[to], places[number]) = (number, to)
    }

    private func forget(_ place: Place) {
        // The number stays taken: places counts them.
        if let number = numbers.removeValue(forKey: place) { places[number] = Place(folder: .root, name: "\0") }
    }

    /// The bytes of the volume, and those left for this user.
    func space() throws -> (total: Int, free: Int) {
        var about = statfs()
        try FileError.check(statfs(root, &about))
        return (Int(clamping: about.f_blocks) * Int(about.f_bsize), Int(clamping: about.f_bavail) * Int(about.f_bsize))
    }
}
