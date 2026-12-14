import SCSITargetKit
// TEMPORARY exploration (not to be committed).
import Foundation
import Testing
@testable import MacXTCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_COLOR_EXPLORE"] != nil))
func exploreColor() throws {
    let env = ProcessInfo.processInfo.environment
    let out = try #require(env["MACXT_COLOR_EXPLORE"])
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_COLOR_HD"])))
    if env["MACXT_COLOR_CLOCK"] != nil { hd.clockTime = Int(Date().timeIntervalSince1970) }
    let rom = env["MACXT_COLOR_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let type: MachineType = env["MACXT_COLOR_MONO"] != nil ? .cube : .colorStation
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: type, turbo: env["MACXT_COLOR_TURBO"] != nil,
                                  screen: env["MACXT_COLOR_HDSCREEN"] != nil ? .hd : .standard, scsiTargets: [0: hd])
    let limit = Int(env["MACXT_COLOR_LIMIT"] ?? "400") ?? 400
    let step = Int(env["MACXT_COLOR_STEP"] ?? "50") ?? 50
    var failure: String?
    if let trap = env["MACXT_COLOR_TRAPPC"].flatMap({ UInt32($0, radix: 16) }) {
        var recent: [UInt32] = []
        while machine.cpu.programCounter != trap, machine.instructions < 200_000_000 {
            let pc = machine.cpu.programCounter
            if recent.last.map({ abs(Int($0) - Int(pc)) > 64 }) ?? true { recent.append(pc); if recent.count > 40 { recent.removeFirst() } }
            try machine.run(instructions: 1)
        }
        let r = machine.cpu.registerSnapshot
        let sp = r.address[7]
        let stack = (0..<8).map { String((try? machine.bus.readLong(at: sp &+ UInt32($0 * 4))) ?? 0xDEAD, radix: 16) }
        print("TRAP at \(machine.instructions) PC=\(String(machine.cpu.programCounter, radix: 16)) stack \(stack) D=\(r.data.map { String($0, radix: 16) }) A=\(r.address.map { String($0, radix: 16) })")
        print("TRAP flow " + recent.map { String($0, radix: 16) }.joined(separator: " "))
        return
    }
    while machine.instructions < limit * 1_000_000, failure == nil {
        let end = machine.instructions + step * 1_000_000
        while machine.instructions < end, failure == nil {
            let before = machine.instructions
            do { try machine.run(instructions: 1000) } catch { failure = "\(error)" }
            if machine.instructions == before && failure == nil { failure = "CPU stopped" }
        }
        let millions = machine.instructions / 1_000_000
        let text = try guestScreenText(machine, savingTo: "\(out)/screen-\(millions).png")
        let frame = machine.bus.rgbaFrame()
        var colored = 0, dark = 0
        var seen = Set<UInt32>()
        for index in stride(from: 0, to: frame.count, by: 4) {
            let r = frame[index], g = frame[index + 1], b = frame[index + 2]
            if r != g || g != b { colored += 1 }
            if r < 128 { dark += 1 }
            seen.insert(UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b))
        }
        print(String(format: "COLOR %dM PC=$%08X colored=%d dark=%d distinct=%d", millions, machine.cpu.programCounter, colored, dark, seen.count))
        print("TEXT " + text.prefix(14).joined(separator: " | "))
    }
    if let failure { print("FAILURE at \(machine.instructions): \(failure)") }
    if env["MACXT_COLOR_MOUSE"] != nil {
        func settle(_ millions: Int) throws { for _ in 0..<millions * 100 { try machine.run(instructions: 10_000, skippingIdle: true) } }
        machine.mouseMove(dx: -3000, dy: -3000); try settle(30)
        let corner = machine.bus.video
        machine.mouseMove(dx: 300, dy: 200); try settle(30)
        let moved = zip(corner, machine.bus.video).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
        // Command-q would log out; a plain key press on the desktop only has to be taken.
        machine.key(0x39, down: true); machine.key(0x39, down: false); try settle(10)
        print("MOUSE bytes changed after moving the pointer: \(moved); record pending after a key: \(machine.bus.keyboardMouseRecordPending)")
    }
    var histogram: [UInt32: Int] = [:]
    for _ in 0..<200_000 {
        try? machine.run(instructions: 10)
        histogram[machine.cpu.programCounter & ~0xF, default: 0] += 1
    }
    if let dump = env["MACXT_COLOR_DUMP"] {
        try Data(machine.bus.ram).write(to: URL(fileURLWithPath: dump))
        let r = machine.cpu.registerSnapshot
        print("REGS PC=" + String(machine.cpu.programCounter, radix: 16) + " D=" + r.data.map { String($0, radix: 16) }.joined(separator: ",") + " A=" + r.address.map { String($0, radix: 16) }.joined(separator: ","))
    }
    print("PCS " + histogram.sorted { $0.value > $1.value }.prefix(12).map { String(format: "$%08X:%d", $0.key, $0.value) }.joined(separator: " "))
    print(String(format: "INT status=$%08X mask=$%08X scr2=$%08X level=%d SR=$%04X", (try? machine.bus.readLong(at: 0x0200_7000)) ?? 0,
                 (try? machine.bus.readLong(at: 0x0200_7800)) ?? 0, (try? machine.bus.readLong(at: 0x0200_D000)) ?? 0,
                 machine.bus.interruptLevel, machine.cpu.registerSnapshot.status))
    let ram = machine.bus.ram
    for base in [0x1FF_E100, 0x3FF_E100, 0x7FF_E100] where base + 0x1000 < ram.count
        && ram[base..<base + 4].elementsEqual([0x00, 0x06, 0x30, 0x61]) {
        print("KLOG " + String(decoding: ram[base + 12..<base + 0x100C].filter { $0 != 0 }, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ¶ "))
    }
}

// TEMPORARY: CPU use of the paced emulation thread.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PACE_HD"] != nil))
func explorePacing() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_PACE_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: env["MACXT_PACE_MONO"] != nil ? .cube : .colorStation, scsiTargets: [0: hd])
    let emulator = Emulator(machine: machine)
    emulator.limitsSpeed = env["MACXT_PACE_UNPACED"] == nil
    emulator.start()
    defer { emulator.stop() }
    func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    var lastCPU = cpuSeconds(), lastTime = ProcessInfo.processInfo.systemUptime
    var last = emulator.latest()
    var lastIdle = 0
    for _ in 0..<(Int(env["MACXT_PACE_STEPS"] ?? "17") ?? 17) {
        Thread.sleep(forTimeInterval: 10)
        let cpu = cpuSeconds(), time = ProcessInfo.processInfo.systemUptime, now = emulator.latest()
        print(String(format: "PACE %4dM instr | %.2fM instr/s | %.1f pictures/s | CPU %.1f%%%@", now.instructions / 1_000_000,
                     Double(now.instructions - last.instructions) / (time - lastTime) / 1e6,
                     Double(now.frame - last.frame) / (time - lastTime), (cpu - lastCPU) / (time - lastTime) * 100,
                     now.failure.map { " FAILURE \($0)" } ?? "")
              + String(format: " | executed %.3fM/s", Double(now.instructions - last.instructions - (machine.idleInstructions - lastIdle)) / (time - lastTime) / 1e6))
        lastIdle = machine.idleInstructions
        lastCPU = cpu; lastTime = time; last = now
    }
}

// TEMPORARY: batched run against the stepwise reference on the real ROM and disk.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_EQ_HD"] != nil))
func exploreEquivalence() throws {
    let env = ProcessInfo.processInfo.environment
    let rom = try Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"))
    let type: MachineType = env["MACXT_EQ_MONO"] != nil ? .cube : .colorStation
    let hd = try #require(env["MACXT_EQ_HD"])
    let total = (Int(env["MACXT_EQ_LIMIT"] ?? "200") ?? 200) * 1_000_000
    let a = try NeXTMachine(rom: rom, model: .m68040, machine: type, scsiTargets: [0: SCSITarget(writableDisk: URL(fileURLWithPath: hd + ".a"))])
    let b = try NeXTMachine(rom: rom, model: .m68040, machine: type, scsiTargets: [0: SCSITarget(writableDisk: URL(fileURLWithPath: hd + ".b"))])
    var t = ProcessInfo.processInfo.systemUptime
    if env["MACXT_EQ_SKIPREF"] == nil { try a.runStepwise(instructions: total) }
    let stepwise = ProcessInfo.processInfo.systemUptime - t
    t = ProcessInfo.processInfo.systemUptime
    var chunk = 0
    while b.instructions < total {
        // Uneven chunks, so that batch boundaries fall everywhere.
        chunk = chunk % 7919 + 1013
        try b.run(instructions: min(chunk, total - b.instructions))
    }
    let batched = ProcessInfo.processInfo.systemUptime - t
    print(String(format: "EQ stepwise %.1fs (%.1f MIPS) batched %.1fs (%.1f MIPS)", stepwise, Double(total) / stepwise / 1e6, batched, Double(total) / batched / 1e6))
    print("EQ instructions \(a.instructions) \(b.instructions) pc \(String(a.cpu.programCounter, radix: 16)) \(String(b.cpu.programCounter, radix: 16))")
    var same = false
    same = a.cpu.m68040 == b.cpu.m68040
    print("EQ cpu \(same) ram \(a.bus.ram == b.bus.ram) video \(a.bus.video == b.bus.video) level \(a.bus.interruptLevel == b.bus.interruptLevel)")
    if a.bus.ram != b.bus.ram {
        let first = try #require(zip(a.bus.ram, b.bus.ram).enumerated().first { $0.element.0 != $0.element.1 }).offset
        let count = zip(a.bus.ram, b.bus.ram).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
        print("EQ ram differs at offset \(String(first, radix: 16)), \(count) bytes")
    }
}

import CoreGraphics
import Vision

private func locate(_ text: String, in video: [UInt8], color: Bool) throws -> (x: Int, y: Int)? {
    let pixels = NeXTBus.rgba(video: video, color: color)
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    let image = try #require(CGImage(
        width: NeXTBus.videoWidth, height: NeXTBus.videoHeight, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: NeXTBus.videoWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    for result in request.results ?? [] where result.topCandidates(1).first?.string.contains(text) == true {
        let box = result.boundingBox
        return (Int(box.midX * Double(NeXTBus.videoWidth)), Int((1 - box.midY) * Double(NeXTBus.videoHeight)))
    }
    return nil
}

// TEMPORARY: pictures a 60 Hz display would get while a window is dragged.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DRAG_HD"] != nil))
func exploreDrag() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_DRAG_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let color = env["MACXT_DRAG_MONO"] == nil
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: color ? .colorStation : .cube, scsiTargets: [0: hd])
    // The start is run directly, so that it is the same every time: boot, pointer on the
    // title bar, button down, and a first move to see that the window follows.
    func runDirect(_ count: Int) throws {
        let end = machine.instructions + count
        while machine.instructions < end { try machine.run(instructions: min(6250, end - machine.instructions), skippingIdle: true) }
    }
    try runDirect(900_000_000)
    let title = try #require(try locate("File Viewer", in: machine.bus.video, color: color))
    machine.mouseMove(dx: -3000, dy: -3000)
    try runDirect(40_000_000)
    machine.mouseMove(dx: title.x, dy: title.y)
    try runDirect(40_000_000)
    machine.mouseButton(left: true, down: true)
    try runDirect(10_000_000)
    machine.mouseMove(dx: 60, dy: 40)
    try runDirect(20_000_000)
    let held = try locate("File Viewer", in: machine.bus.video, color: color)
    print("DRAG title at \(title), after the first move at \(String(describing: held))")
    let emulator = Emulator(machine: machine)
    emulator.limitsSpeed = env["MACXT_DRAG_PACED"] != nil
    emulator.start()
    defer { emulator.stop() }
    func uptime() -> Double { ProcessInfo.processInfo.systemUptime }
    func poll() -> Emulator.Snapshot { emulator.latest() }
    Thread.sleep(forTimeInterval: 0.5)
    print("DRAG START")
    let seconds = Double(env["MACXT_DRAG_SECONDS"] ?? "4") ?? 4
    var pictures = 0, ticks = 0, lastFrame = poll().frame
    let startInstructions = machine.instructions, startIdle = machine.idleInstructions
    let start = uptime()
    var lastChange = start, longest = 0.0
    var shown = poll().video, moves = 0, lastMove = start, longestMove = 0.0
    // A whole window has one left edge: the first pixel that is not desktop in each of
    // the rows it always covers. A picture taken while it is being moved has two.
    func leftEdges(_ video: [UInt8]) -> Set<Int> {
        var edges = Set<Int>()
        for y in 300..<500 {
            let row = y * NeXTBus.colorVideoStride * 2
            var x = 120
            while x < 1000, video[row + x * 2] == 0x55, video[row + x * 2 + 1] & 0xF0 == 0x70 { x += 1 }
            edges.insert(x)
        }
        return edges
    }
    var torn = 0
    while uptime() - start < seconds {
        let forward = Int(uptime() - start) % 2 == 0
        emulator.send(.move(dx: forward ? 3 : -3, dy: forward ? 1 : -1))
        ticks += 1
        let wait = start + Double(ticks) / 60 - uptime()
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        let snapshot = poll()
        if snapshot.frame != lastFrame {
            pictures += 1
            lastFrame = snapshot.frame
            longest = max(longest, uptime() - lastChange)
            lastChange = uptime()
            // The pointer alone changes a few hundred bytes; a window that moved, thousands.
            let changed = zip(snapshot.video, shown).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
            if color {
                let edges = leftEdges(snapshot.video)
                if edges.count > 1 { torn += 1 }
                if pictures % 40 == 1 || (edges.count > 1 && torn < 6) {
                    let o = 300 * NeXTBus.colorVideoStride * 2 + 240
                    print("DRAG edges \(edges.sorted().prefix(8)) bytes at (120,300): \(snapshot.video[o]) \(snapshot.video[o + 1])")
                }
            }
            shown = snapshot.video
            if changed > 4000 {
                moves += 1
                longestMove = max(longestMove, uptime() - lastMove)
                lastMove = uptime()
            }
        }
    }
    let elapsed = uptime() - start
    let ran = machine.instructions - startInstructions, idle = machine.idleInstructions - startIdle
    print(String(format: "DRAG %@ %@: %.1f polls/s, %.1f pictures/s, longest gap %.0f ms, guest %.2fM instr/s, executed %.2fM/s",
                 color ? "color" : "mono", emulator.limitsSpeed ? "paced" : "unpaced", Double(ticks) / elapsed,
                 Double(pictures) / elapsed, longest * 1000, Double(ran) / elapsed / 1e6, Double(ran - idle) / elapsed / 1e6))
    print(String(format: "DRAG window moved in %.1f pictures/s, longest gap %.0f ms", Double(moves) / elapsed, longestMove * 1000))
    print("DRAG torn pictures: \(torn) of \(pictures)")
    print("DRAG title while held at \(String(describing: try locate("File Viewer", in: poll().video, color: color)))")
    emulator.send(.button(left: true, down: false))
    Thread.sleep(forTimeInterval: 1.5)
    print("DRAG title afterwards at \(String(describing: try locate("File Viewer", in: poll().video, color: color)))")
}

/// Top-left of the pixels that differ from `reference` (taken with the pointer in the
/// top-left corner), ignoring that corner: where the pointer is now.
func pointerPosition(_ video: [UInt8], reference: [UInt8], color: Bool) -> (x: Int, y: Int, count: Int)? {
    var minX = Int.max, minY = Int.max, count = 0
    for y in 0..<NeXTBus.videoHeight {
        for x in 0..<1030 where x >= 24 || y >= 24 {
            let differs: Bool
            if color {
                let o = (y * NeXTBus.colorVideoStride + x) * 2
                differs = video[o] != reference[o] || video[o + 1] != reference[o + 1]
            } else {
                let o = y * NeXTBus.videoStride + x / 4, shift = UInt8(6 - (x % 4) * 2)
                differs = (video[o] >> shift) & 3 != (reference[o] >> shift) & 3
            }
            if differs { minX = min(minX, x); minY = min(minY, y); count += 1 }
        }
    }
    return count == 0 ? nil : (minX, minY, count)
}

// TEMPORARY: how the guest scales mouse records that arrive at different spacings.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_MOUSE_HD"] != nil))
func exploreMouseRecords() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_MOUSE_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let color = env["MACXT_MOUSE_MONO"] == nil
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: color ? .colorStation : .cube, scsiTargets: [0: hd])
    func run(_ count: Int) throws {
        let end = machine.instructions + count
        while machine.instructions < end { try machine.run(instructions: min(6250, end - machine.instructions), skippingIdle: true) }
    }
    try run(900_000_000)
    machine.mouseMove(dx: -3000, dy: -3000)
    try run(40_000_000)
    let reference = machine.bus.video
    func position() -> (x: Int, y: Int) { pointerPosition(machine.bus.video, reference: reference, color: color).map { ($0.x, $0.y) } ?? (0, 0) }
    func park() throws {
        machine.mouseMove(dx: -3000, dy: -3000)
        try run(30_000_000)
        machine.mouseMove(dx: 100, dy: 400)
        try run(30_000_000)
    }
    func record(_ dx: Int, _ dy: Int) throws {
        while machine.bus.keyboardMouseRecordPending { try run(500) }
        machine.bus.mouse(dx: dx, dy: dy, left: false, right: false)
    }
    try park()
    print("MOUSE base \(position())")
    for spacing in [100_000, 60_000, 31_250, 31_250, 31_250, 31_250, 12_500, 12_500, 3_000, 3_000] {
        for delta in [4, 2] {
            try park()
            let before = position()
            for _ in 0..<3 { try record(delta, 0); try run(spacing) }
            try run(8_000_000)
            let after = position()
            print("MOUSE spacing \(spacing) 3 records of \(delta): moved \(after.x - before.x), \(after.y - before.y)")
        }
    }
}

// TEMPORARY: how closely the guest's pointer follows steady host mouse movement.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_TRACK_HD"] != nil))
func exploreTracking() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_TRACK_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let color = env["MACXT_TRACK_MONO"] == nil
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: color ? .colorStation : .cube, scsiTargets: [0: hd])
    let emulator = Emulator(machine: machine)
    emulator.limitsSpeed = false
    emulator.start()
    defer { emulator.stop() }
    func uptime() -> Double { ProcessInfo.processInfo.systemUptime }
    func snapshot() -> Emulator.Snapshot { emulator.latest() }
    func settle(_ seconds: Double) { let end = uptime() + seconds; while uptime() < end { _ = snapshot(); Thread.sleep(forTimeInterval: 1.0 / 60) } }
    let deadline = uptime() + 400
    while snapshot().instructions < 900_000_000, uptime() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    settle(2)
    emulator.send(.move(dx: -3000, dy: -3000))
    settle(2)
    let reference = snapshot().video
    func x(_ video: [UInt8]) -> Int { pointerPosition(video, reference: reference, color: color)?.x ?? -1 }
    for paced in [false, true] {
        emulator.limitsSpeed = paced
        for speed in [3, 7, 12, 20, 35] {
            emulator.send(.move(dx: -3000, dy: -3000))
            settle(1)
            emulator.send(.move(dx: 100, dy: 400))
            settle(1.5)
            let origin = x(snapshot().video)
            let frames = min(60, 800 / speed)
            var videos: [[UInt8]] = []
            let start = uptime()
            for frame in 1...frames + 12 {
                if frame <= frames { emulator.send(.move(dx: speed, dy: 0)) }
                let wait = start + Double(frame) / 60 - uptime()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                videos.append(snapshot().video)
            }
            let positions = videos.map { x($0) - origin }
            let moving = Array(positions.prefix(frames))
            let lags = moving.enumerated().map { speed * ($0.offset + 1) - $0.element }
            let steps = zip(moving.dropFirst(), moving).map { $0 - $1 }
            let mean = Double(steps.reduce(0, +)) / Double(steps.count)
            let deviation = (steps.map { pow(Double($0) - mean, 2) }.reduce(0, +) / Double(steps.count)).squareRoot()
            let last = try #require(positions.last)
            let maxLag = try #require(lags.max())
            let minStep = try #require(steps.min()), maxStep = try #require(steps.max())
            let arrival = positions.firstIndex { $0 == last }.map { $0 + 1 - frames } ?? 99
            print(String(format: "TRACK %@ %2d px/frame: lag mean %.1f max %d px | step mean %.1f dev %.1f min %d max %d | end %d of %d, settled %d frames after the last move",
                         paced ? "paced  " : "unpaced", speed, Double(lags.reduce(0, +)) / Double(lags.count), maxLag, mean, deviation,
                         minStep, maxStep, last, speed * frames, arrival))
            if env["MACXT_TRACK_VERBOSE"] != nil { print("TRACK steps " + steps.map(String.init).joined(separator: " ")) }
        }
    }
}

// TEMPORARY: when the guest writes video memory while a window is dragged.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_GAP_HD"] != nil))
func exploreDrawGaps() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_GAP_HD"])))
    let rom = NSHomeDirectory() + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let color = env["MACXT_GAP_MONO"] == nil
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: color ? .colorStation : .cube, scsiTargets: [0: hd])
    func run(_ count: Int) throws {
        let end = machine.instructions + count
        while machine.instructions < end { try machine.run(instructions: min(6250, end - machine.instructions), skippingIdle: true) }
    }
    try run(900_000_000)
    let title = try #require(try locate("File Viewer", in: machine.bus.video, color: color))
    machine.mouseMove(dx: -3000, dy: -3000)
    try run(40_000_000)
    machine.mouseMove(dx: title.x, dy: title.y)
    try run(40_000_000)
    machine.mouseButton(left: true, down: true)
    try run(10_000_000)
    let every = Int(env["MACXT_GAP_EVERY"] ?? "100000") ?? 100_000
    let chunk = 250
    // One letter per run of chunks: B = video writes, Q = none, I = idle loop passed over.
    var runs: [(kind: Character, chunks: Int, writes: Int)] = []
    let end = machine.instructions + 12_000_000
    var nextMove = machine.instructions
    while machine.instructions < end {
        if machine.instructions >= nextMove { machine.mouseMove(dx: 3, dy: 1); nextMove += every }
        let writes = machine.bus.videoWrites, idle = machine.idleInstructions
        try machine.run(instructions: chunk, skippingIdle: true)
        let wrote = machine.bus.videoWrites - writes
        let kind: Character = wrote > 0 ? "B" : machine.idleInstructions != idle ? "I" : "Q"
        if runs.last?.kind == kind { runs[runs.count - 1].chunks += 1; runs[runs.count - 1].writes += wrote }
        else { runs.append((kind, 1, wrote)) }
    }
    print("GAP runs (\(chunk) instructions a chunk, move every \(every)): " + runs.prefix(400).map { "\($0.kind)\($0.chunks)" + ($0.kind == "B" ? "(\($0.writes))" : "") }.joined(separator: " "))
    for kind in ["Q", "I"] as [Character] {
        var histogram: [Int: Int] = [:]
        for r in runs where r.kind == kind { histogram[r.chunks < 4 ? r.chunks : r.chunks < 8 ? 4 : r.chunks < 16 ? 8 : r.chunks < 32 ? 16 : r.chunks < 64 ? 32 : r.chunks < 128 ? 64 : r.chunks < 256 ? 128 : 256, default: 0] += 1 }
        print("GAP \(kind) run lengths in chunks (bucket floor: count): " + histogram.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
    }
    let big = runs.filter { $0.kind == "B" && $0.writes > 20_000 }
    print("GAP \(runs.filter { $0.kind == "B" }.count) busy runs, \(big.count) with more than 20000 writes; total writes \(runs.reduce(0) { $0 + $1.writes })")
}

import Metal

// TEMPORARY: what one new picture costs the main thread and the emulation thread.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BENCH"] != nil))
func benchPicture() throws {
    func time(_ label: String, _ runs: Int = 60, _ body: () -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<runs { body() }
        print(String(format: "BENCH %@: %.2f ms each", label, (ProcessInfo.processInfo.systemUptime - start) / Double(runs) * 1000))
    }
    var colorVideo = [UInt8](repeating: 0, count: 2 * 1024 * 1024)
    for i in colorVideo.indices { colorVideo[i] = UInt8(truncatingIfNeeded: i &* 31) }
    let monoVideo = Array(colorVideo.prefix(256 * 1024))
    var sink = 0
    time("rgba color (main thread, per picture)") { sink &+= Int(NeXTBus.rgba(video: colorVideo, color: true)[5]) }
    time("rgba mono  (main thread, per picture)") { sink &+= Int(NeXTBus.rgba(video: monoVideo)[5]) }
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    let pixels = NeXTBus.rgba(video: colorVideo, color: true)
    time("texture upload of 3.7 MB RGBA (main thread, per picture)") { renderer.upload(pixels) }
    var copy = colorVideo
    time("publish color: memcmp 2 MiB + copy-on-write 2 MiB (emulation thread, per picture)") {
        let snapshot = copy
        sink &+= snapshot.withUnsafeBytes { a in colorVideo.withUnsafeBytes { b in Int(memcmp(a.baseAddress, b.baseAddress, a.count)) } }
        copy[sink & 0xFFFF] &+= 1 // first write after a snapshot copies the array
        sink &+= Int(snapshot[0])
    }
    print("BENCH sink \(sink & 1)")
}
