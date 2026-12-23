import AppKit
import Testing
import UserModeNetwork
@testable import MacXTCore

private let environment = ProcessInfo.processInfo.environment

/// Opt-in, and nothing is seen of it on the Mac: MACXT_CLIP_HD is a disk image (it is cloned) whose user "me", without
/// a password, has SharedClipboard.app and .agent/tools/clipboard-probe's probe, into and jobs.sh in his home folder (make-disk.sh there). jobs.sh, started by
/// telnet, runs what is put into the shared folder. MACXT_CLIP_ROM: the ROM.
@MainActor @Test(.enabled(if: environment["MACXT_CLIP_HD"] != nil), .timeLimit(.minutes(6)))
func whatIsCopiedGoesBothWays() async throws {
    let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
    let folder = work.appendingPathComponent("folder"), disk = work.appendingPathComponent("hd.img")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: work) }
    try files.copyItem(at: URL(fileURLWithPath: environment["MACXT_CLIP_HD"]!), to: disk)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let session = EmulatorSession(arguments: ["MacXT"])
    session.macClipboard = board
    (session.cdDrive, session.compiledCode) = (false, true)
    (session.romURL, session.hardDiskURL, session.sharedFolder) = (URL(fileURLWithPath: try #require(environment["MACXT_CLIP_ROM"])), disk, folder)
    if environment["MACXT_CLIP_TURBO"] != nil { session.machine = .cubeTurbo }
    let renderer = try #require(session.renderer), unseen = try #require(UnseenSession(session)), (view, window) = (unseen.view, unseen.window)
    defer { unseen.end() }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    func until(_ seconds: Double, _ isTrue: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 20) { if isTrue() { return true }; await pause(0.05) }
        return isTrue()
    }
    func save(_ name: String) throws {
        guard let folder = environment["MACXT_CLIP_PICTURES"] else { return }
        let (w, h) = (view.screen.width, view.screen.height), picture = try renderer.renderOffscreen(width: w, height: h)
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: Data(picture) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
    func press(_ keyCode: UInt16) async {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let key = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
            if kind == .keyDown { view.keyDown(with: key) } else { view.keyUp(with: key) }
            await pause(0.1)
        }
    }
    func click(_ x: Double, _ y: Double) async {      // once
        let area = view.guestScreenRect, zoom = area.width / Double(view.screen.width)
        func send(_ kind: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: view.convert(NSPoint(x: area.minX + (x + 0.5) * zoom, y: area.maxY - (y + 0.5) * zoom), to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseMoved(with: send(.mouseMoved))
        await pause(0.5)
        view.mouseDown(with: send(.leftMouseDown))
        await pause(0.1)
        view.mouseUp(with: send(.leftMouseUp))
    }
    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    /// Runs commands in the guest, as its user, and answers what they said.
    var jobs = 0
    func guest(_ commands: String) async throws -> String {
        jobs += 1
        try Data((commands + "\n").utf8).write(to: file("job.new"))
        try files.moveItem(at: file("job.new"), to: file("job\(jobs)"))
        let isDone = await until(60) { (try? Data(contentsOf: file("done\(jobs)")))?.isEmpty == false }
        try #require(isDone)
        return (try? String(contentsOf: file("out\(jobs)"), encoding: .isoLatin1)) ?? ""
    }
    func copy(_ fill: () -> Void) { board.clearContents(); fill(); view.onClipboard?(.cameToFront) }
    func fromGuest() async -> Bool { let count = board.changeCount; view.onClipboard?(.left); return await until(10) { board.changeCount != count } }

    let port: UInt16 = 18_023
    session.forwardedPorts = [try #require(ForwardedPort("\(port):23"))]
    session.start()
    await pause(Double(environment["MACXT_CLIP_BOOT"] ?? "60")!)
    try save("desktop")
    var line = try TelnetLine(port: port, runs: "./into `ps -axc | awk '/Workspace/ {print $1}'` sh jobs.sh")
    try #require(await until(60) { files.fileExists(atPath: file("up").path) })

    // Turned on in the guest, with Return.
    copy { board.setString("before it was there: \u{E4}", forType: .string) }
    _ = try await guest("/me/SharedClipboard.app/SharedClipboard > /dev/null 2>&1 &")
    await pause(6)
    try save("asks")
    await press(36)
    await pause(4)
    try save("on")
    await press(36)
    await pause(2)
    let state = try await guest("ls -a /me/.MacXTClipboard; dread loginwindow Workspace; ps -ax | grep serve | grep -v grep")
    print("CLIP state", state)
    #expect(state.contains("-serve") && state.contains("loginwindow Workspace"))

    // To the guest: what was waiting, then text, styled text and a picture.
    func guestHas(_ letter: String) async throws -> Data {
        let name = "got\(jobs)", said = try await guest("/me/probe get \(letter) \(name)")
        print("CLIP guest", letter, said)
        return said.hasPrefix("got") ? try Data(contentsOf: file(name)) : Data()
    }
    #expect(try await guestHas("T") == Data("before it was there: ".utf8) + [0xD9])
    let styled = NSAttributedString(string: "styled", attributes: [.font: NSFont(name: "Times-Bold", size: 18)!, .foregroundColor: NSColor.red])
    copy { board.setData(styled.rtf(from: NSRange(location: 0, length: 6))!, forType: .rtf); board.setString("styled", forType: .string) }
    await pause(1)
    let rich = String(decoding: try await guestHas("R"), as: UTF8.self)
    #expect(rich.contains("styled") && rich.contains("\\fs36\\b") && rich.contains("\\red255\\green0"))
    let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for x in 0..<300 { for y in 0..<200 { picture.setColor(NSColor(deviceRed: Double(x) / 300, green: Double(y) / 200, blue: 0.5, alpha: 1), atX: x, y: y) } }
    copy { board.setData(picture.representation(using: .png, properties: [:]), forType: .png) }
    await pause(1)
    let tiff = try await guestHas("I")
    #expect(tiff.count > 180_000 && NSBitmapImageRep(data: tiff)?.pixelsWide == 300)
    let shown = try await guest("tiffutil -info got\(jobs - 1) | head -20; tiffutil -lzw got\(jobs - 1) -out small; /me/probe put I small")
    print("CLIP tiffutil", shown)

    // And back: the picture NeXT's own tool wrote, styled text and text; nothing if nothing is new.
    #expect(await fromGuest())
    #expect(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide == 300 && board.string(forType: .string) == nil)
    try Data("{\\rtf0\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}\\f0\\b\\fs48 Gr".utf8 + [0xF6, 0xFB] + "e}".utf8).write(to: file("rtf"))
    _ = try await guest("/me/probe put R rtf")
    #expect(await fromGuest())
    print("CLIP rtf back", board.string(forType: .string) ?? "none")
    #expect(board.string(forType: .string)?.hasPrefix("Gr") == true && board.data(forType: .rtf) != nil)
    try Data([0xD9] + "bc\nd".utf8).write(to: file("text"))
    _ = try await guest("/me/probe put T text")
    #expect(await fromGuest())
    #expect(board.string(forType: .string) == "\u{E4}bc\nd")
    let nothing = await fromGuest()
    #expect(!nothing)

    // It is there again after a new start, without anybody's help.
    do {
        _ = try await guest("sync; sync")
        session.reset()
        try? files.removeItem(at: file("up"))
        copy { board.setString("after a start", forType: .string) }
        await pause(Double(environment["MACXT_CLIP_BOOT"] ?? "60")! + 25)
        line = try TelnetLine(port: port, runs: "./into `ps -axc | awk '/Workspace/ {print $1}'` sh jobs.sh \(jobs + 1)")
        try #require(await until(60) { files.fileExists(atPath: file("up").path) })
        try save("again")
        #expect(try await guestHas("T") == Data("after a start".utf8))
    }

    // And off again: the second button of the question.
    _ = try await guest("/me/SharedClipboard.app/SharedClipboard > /dev/null 2>&1 &")
    await pause(6)
    try save("asks-off")
    let off = (environment["MACXT_CLIP_OFF"] ?? "592,349").split(separator: ",").compactMap { Double($0) }
    await click(off[0], off[1])
    await pause(4)
    await press(36)
    await pause(2)
    let after = try await guest("ls -a /me/.MacXTClipboard; dread loginwindow Workspace; ps -ax | grep serve | grep -v grep")
    print("CLIP after", after)
    #expect(!after.contains("-serve") && !after.contains("login\n"))
}

/// A telnet login as "me" that runs one command and stays open.
private final class TelnetLine: @unchecked Sendable {
    private let socket: Int32
    init(port: UInt16, runs command: String) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(sin_len: 16, sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian, sin_addr: in_addr(s_addr: UInt32(0x7F00_0001).bigEndian), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, 16) } }
        try #require(result == 0)
        Thread { [socket] in
            var left = [("login: ", "me"), ("> ", command)][...], heard = "", input = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = recv(socket, &input, input.count, 0)
                guard count > 0 else { return }
                var at = 0
                while at < count {
                    if input[at] == 255, at + 2 < count {
                        let (asks, option) = (input[at + 1], input[at + 2])
                        // It may echo and go on without waiting (1 and 3); all else is refused, as is all it wants of this side.
                        if asks == 251 { _ = send(socket, [255, option == 1 || option == 3 ? 253 : 254, option] as [UInt8], 3, 0) }
                        if asks == 253 { _ = send(socket, [255, 252, option] as [UInt8], 3, 0) }
                        at += 3
                    } else {
                        if input[at] != 0 { heard.unicodeScalars.append(Unicode.Scalar(input[at])) }
                        at += 1
                    }
                }
                if let (prompt, line) = left.first, heard.contains(prompt) {
                    left.removeFirst()
                    heard = ""
                    let bytes = Array((line + "\r\0").utf8)
                    _ = send(socket, bytes, bytes.count, 0)
                }
            }
        }.start()
    }
    func hangUp() { shutdown(socket, SHUT_RDWR) }
}
