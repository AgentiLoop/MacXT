import Foundation
import Testing
@testable import SharedFolder

/// A folder of its own, and the calls a NeXT would make.
private final class Guest {
    let base: URL, folder: URL, shared: SharedFolder
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        folder = base.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: base.appendingPathComponent("outside"))
        shared = SharedFolder(folder)
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    func call(_ program: Int, _ procedure: UInt32, _ arguments: XDRWriter) -> SharedFolder.Answer {
        let call = SharedFolder.Call(procedure: procedure, user: 20, group: 30, arguments: arguments.bytes[...])
        return program == 0 ? shared.files(call) : shared.mount(call)
    }
    /// The status, and what follows it.
    func files(_ procedure: UInt32, _ arguments: XDRWriter) -> (UInt32, XDRReader) {
        guard case let .result(bytes) = call(0, procedure, arguments) else { return (.max, XDRReader([])) }
        var reader = XDRReader(bytes[...])
        return (reader.long() ?? .max, reader)
    }
    var root: [UInt8] {
        guard case let .result(bytes) = call(1, 1, XDRWriter().string("/Shared")), bytes.count == 36 else { return [] }
        return Array(bytes.dropFirst(4))
    }
    func named(_ folder: [UInt8], _ name: String) -> XDRWriter { XDRWriter().raw(folder).string(name) }
    func look(_ name: String, in folder: [UInt8]? = nil) -> (UInt32, [UInt8]) {
        var (status, rest) = files(4, named(folder ?? root, name))
        return (status, rest.fixed(32).map(Array.init) ?? [])
    }
    static func attributes(_ writer: XDRWriter, mode: UInt32 = .max, size: UInt32 = .max) -> XDRWriter {
        writer.long(mode).long(UInt32.max).long(UInt32.max).long(size).long(UInt32.max).long(UInt32.max).long(UInt32.max).long(UInt32.max)
    }
    func make(_ name: String, in folder: [UInt8]? = nil, mode: UInt32 = 0o644) -> (UInt32, [UInt8]) {
        var (status, rest) = files(9, Self.attributes(named(folder ?? root, name), mode: mode))
        return (status, rest.fixed(32).map(Array.init) ?? [])
    }
    func write(_ file: [UInt8], _ offset: UInt32, _ bytes: [UInt8]) -> UInt32 {
        files(8, XDRWriter().raw(file).long(0).long(offset).long(0).opaque(bytes)).0
    }
    func read(_ file: [UInt8], _ offset: UInt32, _ count: UInt32) -> (UInt32, [UInt8]) {
        var (status, rest) = files(6, XDRWriter().raw(file).long(offset).long(count).long(0))
        guard status == 0, rest.fixed(68) != nil else { return (status, []) }
        return (status, rest.opaque(limit: 8192).map(Array.init) ?? [])
    }
    func list(_ folder: [UInt8], bytes: UInt32 = 1024) -> [String] {
        var names: [String] = [], cookie: UInt32 = 0
        for _ in 0..<10_000 {
            var (status, rest) = files(16, XDRWriter().raw(folder).long(cookie).long(bytes))
            guard status == 0 else { return ["status \(status)"] }
            while rest.long() == 1 {
                _ = rest.long()
                names.append(String(decoding: rest.opaque() ?? [], as: UTF8.self))
                cookie = rest.long()!
            }
            if rest.long() == 1 { return names }
        }
        return ["no end"]
    }
}

@Test func onlyTheFolderIsMounted() throws {
    let guest = try Guest()
    #expect(guest.root.count == 32)
    #expect(guest.call(1, 1, XDRWriter().string("/")) == .result([0, 0, 0, 2]))
    #expect(guest.call(1, 5, XDRWriter()) == .result(XDRWriter().long(1).string("/Shared").long(0).long(0).bytes))
    #expect(guest.call(0, 18, XDRWriter()) == .noSuchProcedure && guest.call(0, 4, XDRWriter()) == .garbage)
    guest.shared.folder = nil
    #expect(guest.root.isEmpty)
}

@Test func filesAreWrittenReadRenamedAndRemoved() throws {
    let guest = try Guest(), root = guest.root
    let (made, file) = guest.make("a")
    #expect(made == 0)
    let bytes = (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    for start in stride(from: 0, to: bytes.count, by: 8192) { #expect(guest.write(file, UInt32(start), Array(bytes[start..<min(bytes.count, start + 8192)])) == 0) }
    #expect(try Data(contentsOf: guest.folder.appendingPathComponent("a")) == Data(bytes))
    #expect(guest.read(file, 8192, 8192).1 == Array(bytes[8192..<16384]) && guest.read(file, 19_999, 100).1 == [bytes[19_999]] && guest.read(file, 30_000, 8).1 == [])
    // The handle is the file's, whatever it is called and wherever it lies.
    #expect(guest.files(14, Guest.attributes(guest.named(root, "f"), mode: 0o755)).0 == 0)
    let folder = guest.look("f").1
    #expect(guest.files(11, guest.named(root, "a").raw(folder).string("b")).0 == 0)
    #expect(guest.read(file, 0, 4).1 == Array(bytes[0..<4]) && guest.look("a").0 == 2 && guest.look("b", in: folder) == (0, file))
    #expect(guest.look("..", in: folder) == (0, root))
    #expect(guest.files(15, guest.named(root, "f")).0 == 66 && guest.files(10, guest.named(root, "f")).0 == 21)
    #expect(guest.files(2, Guest.attributes(XDRWriter().raw(file), size: 3)).0 == 0 && guest.read(file, 0, 99).1 == Array(bytes[0..<3]))
    #expect(guest.files(10, guest.named(folder, "b")).0 == 0 && guest.read(file, 0, 4).0 == 70)
    #expect(guest.files(15, guest.named(root, "f")).0 == 0 && guest.list(root) == [".", ".."])
}

@Test func nothingOutsideTheFolderCanBeReached() throws {
    let guest = try Guest(), root = guest.root, outside = guest.base.appendingPathComponent("outside")
    try FileManager.default.createSymbolicLink(at: guest.folder.appendingPathComponent("out"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(at: guest.folder.appendingPathComponent("up"), withDestinationURL: guest.base)
    #expect(guest.look("..") == (0, root))
    for name in ["../outside", "/etc/hosts", "", "a\0b"] { #expect(guest.look(name).0 != 0) }
    // A link is text to the NeXT, which follows it among its own files.
    let (_, out) = guest.look("out"), (_, up) = guest.look("up")
    #expect(guest.read(out, 0, 10).0 == 13 && guest.write(out, 0, [1]) == 13 && guest.look("outside", in: up).0 == 20 && guest.make("new", in: up).0 == 20)
    #expect(guest.make("out").0 == 17)
    var (status, text) = guest.files(5, XDRWriter().raw(out))
    #expect(status == 0 && text.opaque().map { String(decoding: $0, as: UTF8.self) } == outside.path)
    // A file that was in the folder and is moved out is lost to the NeXT; so is an invented handle.
    let (_, file) = guest.make("mine")
    try FileManager.default.moveItem(at: guest.folder.appendingPathComponent("mine"), to: guest.base.appendingPathComponent("folder2"))
    #expect(guest.read(file, 0, 1).0 == 70)
    var about = stat()
    lstat(outside.path, &about)
    var forged = file
    withUnsafeBytes(of: UInt64(about.st_ino).bigEndian) { forged.replaceSubrange(16..<24, with: $0) }
    withUnsafeBytes(of: UInt32(truncatingIfNeeded: about.st_birthtimespec.tv_sec).bigEndian) { forged.replaceSubrange(24..<28, with: $0) }
    #expect(guest.read(forged, 0, 1).0 == 70)
    #expect(guest.files(1, XDRWriter().raw([UInt8](repeating: 0, count: 32))).0 == 70)
    #expect(try String(contentsOf: outside, encoding: .utf8) == "secret")
}

@Test func aReadOnlyFolderIsNotChanged() throws {
    let guest = try Guest(), root = guest.root, (_, file) = guest.make("a")
    #expect(guest.write(file, 0, [1, 2]) == 0)
    guest.shared.isReadOnly = true
    #expect(guest.read(file, 0, 9) == (0, [1, 2]) && guest.write(file, 0, [3]) == 30 && guest.make("b").0 == 30 && guest.files(10, guest.named(root, "a")).0 == 30)
    var (_, about) = guest.files(1, XDRWriter().raw(file))
    _ = about.long()
    #expect(about.long().map { $0 & 0o222 } == 0)
    guest.shared.isReadOnly = false
    #expect(guest.write(file, 0, [3]) == 0)
}

@Test func everyNameComesBackAsItWas() throws {
    let guest = try Guest(), root = guest.root
    let names = ["Grüße “x” 中.txt", "=4E2D=", "plain", "e\u{301}te", "日本語"]
    for name in names { try Data(name.utf8).write(to: guest.folder.appendingPathComponent(name)) }
    try Data().write(to: guest.folder.appendingPathComponent(".DS_Store"))
    var entries: [[UInt8]] = []
    var (_, rest) = guest.files(16, XDRWriter().raw(root).long(0).long(8192))
    while rest.long() == 1 { _ = rest.long(); entries.append(Array(rest.opaque()!)); _ = rest.long() }
    #expect(entries.count == 2 + names.count)
    var found: Set<String> = []
    for entry in entries.dropFirst(2) {
        var (status, file) = guest.files(4, XDRWriter().raw(root).opaque(entry))
        #expect(status == 0)
        found.insert(String(decoding: guest.read(Array(file.fixed(32)!), 0, 99).1, as: UTF8.self))
    }
    #expect(found == Set(names))
}

/// `rm -r` removes what it has just been told of, and reads on.
@Test func aFolderIsReadToItsEndWhileItIsEmptied() throws {
    let guest = try Guest(), root = guest.root
    for number in 0..<700 { try Data().write(to: guest.folder.appendingPathComponent("f\(number)")) }
    #expect(Set(guest.list(root)).count == 702 && guest.list(root).count == 702)
    var cookie: UInt32 = 0, ended = false
    while !ended {
        var (_, rest) = guest.files(16, XDRWriter().raw(root).long(cookie).long(512))
        while rest.long() == 1 {
            _ = rest.long()
            let name = String(decoding: rest.opaque()!, as: UTF8.self)
            cookie = rest.long()!
            if name.hasPrefix("f") { #expect(guest.files(10, guest.named(root, name)).0 == 0) }
        }
        ended = rest.long() == 1
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: guest.folder.path).isEmpty)
}

@Test func aFileMadeWithoutWritePermissionCanBeFilled() throws {
    let guest = try Guest(), (_, file) = guest.make("a", mode: 0o444)
    #expect(guest.write(file, 0, [1, 2, 3]) == 0 && guest.read(file, 0, 9).1 == [1, 2, 3])
    #expect(try FileManager.default.attributesOfItem(atPath: guest.folder.appendingPathComponent("a").path)[.posixPermissions] as? Int == 0o444)
}

/// A file the Mac has made read-only is not written to, and its permissions are not touched to do so.
@Test func aReadOnlyFileOfTheMacsStaysAsItIs() throws {
    let guest = try Guest(), path = guest.folder.appendingPathComponent("kept").path
    try Data("as it was".utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path)
    let (found, file) = guest.look("kept")
    #expect(found == 0 && guest.read(file, 0, 99).1 == Array("as it was".utf8))
    #expect(guest.write(file, 0, [1, 2, 3]) == UInt32(EACCES))
    #expect(try String(contentsOfFile: path, encoding: .utf8) == "as it was")
    #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o444)
}

/// The guest's numbers for files count up from 1 in the order the files are met, the folder first, and
/// a folder's list gives each file the number its attributes have.
@Test func filesAreNumberedInTheOrderTheyAreMet() throws {
    let guest = try Guest(), root = guest.root
    func number(_ file: [UInt8]) -> UInt32 {
        var (status, rest) = guest.files(1, XDRWriter().raw(file))
        guard status == 0, let attributes = rest.fixed(68) else { return 0 }
        var fields = XDRReader(attributes.dropFirst(40))
        return fields.long() ?? 0
    }
    #expect(number(root) == 1)
    let first = guest.make("first").1, second = guest.make("second").1
    #expect(number(first) == 2 && number(second) == 3 && number(guest.look("first").1) == 2)
    var (status, rest) = guest.files(16, XDRWriter().raw(root).long(0).long(1024))
    var listed: [String: UInt32] = [:]
    while status == 0, rest.long() == 1 {
        let listedNumber = rest.long()!
        listed[String(decoding: rest.opaque() ?? [], as: UTF8.self)] = listedNumber
        _ = rest.long()
    }
    #expect(listed == [".": 1, "..": 1, "first": 2, "second": 3])
}
