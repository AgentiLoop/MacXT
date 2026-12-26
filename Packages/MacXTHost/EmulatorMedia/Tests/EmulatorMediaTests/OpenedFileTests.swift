import Darwin
import Foundation
import Testing
@testable import EmulatorMedia

@Test func unsupportedMediaTypesAreRejectedWithoutWaiting() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fifo = directory.appendingPathComponent("pipe")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    for path in [directory.path, fifo.path] {
        for writable in [false, true] {
            do {
                _ = try OpenedFile(path: path, writable: writable)
                Issue.record("Unsupported media type was accepted")
            } catch Media.MediaError.cannotOpen(_, let reason) {
                #expect(reason == "Not a regular file or device")
            }
        }
    }
}

@Test func supportedMediaRetainsBlockingIO() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(repeating: 0, count: 512).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    for writable in [false, true] {
        let file = try OpenedFile(path: url.path, writable: writable)
        #expect(file.isWritable == writable)
        #expect(!file.isDevice && file.byteCount == 512)
        #expect(fcntl(file.descriptor.number, F_GETFL) & O_NONBLOCK == 0)
    }
    do {
        _ = try OpenedFile(path: "/dev/null", writable: false)
        Issue.record("An empty device was accepted")
    } catch Media.MediaError.empty(let path) {
        #expect(path == "/dev/null")
    }
}
