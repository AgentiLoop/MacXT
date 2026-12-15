import Darwin
import Foundation
import Testing
import EmulatorMedia

@Test func ssdPartialWriteFailureReloadsChangedPrefix() throws {
    let childKey = "MACXT_SSD_PARTIAL_WRITE_CHILD"
    guard ProcessInfo.processInfo.environment[childKey] == "1" else {
        let arguments = CommandLine.arguments
        let bundleFlag = try #require(arguments.firstIndex(of: "--test-bundle-path"))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: arguments[0])
        child.arguments = ["--test-bundle-path", arguments[bundleFlag + 1],
                           "--testing-library", "swift-testing",
                           "--filter", "ssdPartialWriteFailureReloadsChangedPrefix"]
        var environment = ProcessInfo.processInfo.environment
        environment[childKey] = "1"
        child.environment = environment
        try child.run()
        let deadline = Date().addingTimeInterval(60)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
        #expect(child.terminationReason == .exit && child.terminationStatus == 0)
        return
    }

    let page = 64 * 1024
    let original = Data((0..<(4 * page + 37)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try original.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let media = try Media(url: url, writable: true, backend: .solidState)
    let snapshots = try (0..<5).map { index in
        try #require(media.read(index * page..<min((index + 1) * page, original.count)))
    }
    let start = page - 19
    let boundary = 2 * page + 23
    let bytes = [UInt8](repeating: 0xA5, count: 2 * page + 79)
    var saved = rlimit()
    try #require(getrlimit(RLIMIT_FSIZE, &saved) == 0)
    var limited = saved
    limited.rlim_cur = rlim_t(boundary)
    let previousSignal = signal(SIGXFSZ, SIG_IGN)
    defer { signal(SIGXFSZ, previousSignal) }
    try #require(setrlimit(RLIMIT_FSIZE, &limited) == 0)
    defer { setrlimit(RLIMIT_FSIZE, &saved) }
    let succeeded = media.write(bytes, at: start)
    let failure = errno
    try #require(setrlimit(RLIMIT_FSIZE, &saved) == 0)
    #expect(!succeeded)
    #expect(failure == EFBIG)

    var expected = original
    expected.replaceSubrange(start..<boundary, with: bytes.prefix(boundary - start))
    #expect(try Data(contentsOf: url) == expected)
    #expect(media.read(0..<original.count) == expected)
    for index in snapshots.indices {
        #expect(snapshots[index] == original.subdata(in: index * page..<min((index + 1) * page, original.count)))
    }
    #expect(media.write(bytes, at: start))
    expected.replaceSubrange(start..<(start + bytes.count), with: bytes)
    #expect(media.read(0..<original.count) == expected)
    #expect(try Data(contentsOf: url) == expected)
}
