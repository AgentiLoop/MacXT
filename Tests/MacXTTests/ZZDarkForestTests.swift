import EmulatorAudio
import MC68HC68T1Clock
import NeXTdimension
import SCSITargetKit
// TEMPORARY exploration (not to be committed).
import CoreGraphics
import Foundation
import Testing
import Vision
@testable import DSP56003
@testable import MacXTCore
@testable import MacXTMachine

private func screenTexts(_ machine: NeXTMachine, savingTo path: String? = nil, zoom: [Int]? = nil) throws -> [(text: String, x: Int, y: Int)] {
    let width = machine.bus.screen.width, height = machine.bus.screen.height
    var pixels = machine.bus.rgbaFrame()
    if let board = machine.bus.dimension?.board {
        pixels = DimensionBoard.rgba(vram: board.vram, enabled: board.displayEnabled)
    }
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    let image = try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    if let path, let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    if let zoom {
        let crop = try #require(image.cropping(to: CGRect(x: zoom[0], y: zoom[1], width: zoom[2], height: zoom[3])))
        let context = try #require(CGContext(data: nil, width: zoom[2] * 3, height: zoom[3] * 3, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: zoom[2] * 3, height: zoom[3] * 3))
        try VNImageRequestHandler(cgImage: try #require(context.makeImage())).perform([request])
        return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap {
            guard let text = $0.topCandidates(1).first?.string else { return nil }
            return (text, zoom[0] + Int($0.boundingBox.midX * Double(zoom[2])), zoom[1] + Int((1 - $0.boundingBox.midY) * Double(zoom[3])))
        }
    }
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap {
        guard let text = $0.topCandidates(1).first?.string else { return nil }
        return (text, Int($0.boundingBox.midX * Double(width)), Int((1 - $0.boundingBox.midY) * Double(height)))
    }
}

/// MACXT_DF_SCRIPT: steps separated by ";":
/// run:N (millions), text, type:STRING, key:HEX[+MODHEX], click:TEXT, dclick:TEXT, at:X,Y (click), dat:X,Y, shot:NAME, klog
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DF_HD"] != nil))
func exploreDarkForest() throws {
    let env = ProcessInfo.processInfo.environment
    let out = env["MACXT_DF_OUT"] ?? "/tmp/macxt-df"
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_DF_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    let rom = env["MACXT_DF_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040 (turbo)/Rev_3.3_v74.BIN"
    let type = MachineType(rawValue: env["MACXT_DF_MACHINE"] ?? "") ?? .colorStationTurbo
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040, machine: type, scsiTargets: [0: hd],
                                  dimensionROM: env["MACXT_DF_DIMENSION"].map { try Data(contentsOf: URL(fileURLWithPath: $0)) })
    var failure: String?
    let sink = SoundBuffer()
    machine.bus.soundSink = sink
    var audio: [Int16] = []
    func drain() { while case let s = sink.take(frames: 1 << 15), !s.isEmpty { audio += s } }
    func run(_ millions: Int) {
        let end = machine.instructions + millions * 1_000_000
        while machine.instructions < end, failure == nil {
            let before = machine.instructions
            do { try machine.run(instructions: 6250, skippingIdle: true) } catch { failure = "\(error)" }
            if let fault = machine.bus.dspBoard.fault { failure = "DSP: \(fault)" }
            if machine.instructions == before && failure == nil { failure = "CPU stopped" }
            drain()
        }
    }
    let codes: [Character: UInt8] = [
        "a": 0x39, "s": 0x3A, "d": 0x3B, "f": 0x3C, "h": 0x40, "g": 0x3D, "z": 0x31, "x": 0x32, "c": 0x33, "v": 0x34,
        "b": 0x35, "q": 0x42, "w": 0x43, "e": 0x44, "r": 0x45, "y": 0x47, "t": 0x48, "o": 0x07, "u": 0x46, "i": 0x06,
        "p": 0x08, "l": 0x2D, "j": 0x3F, "k": 0x3E, "n": 0x37, "m": 0x36, ".": 0x2F, "/": 0x30, "\n": 0x2A, " ": 0x38,
        "1": 0x4A, "2": 0x4B, "-": 0x1D,
    ]
    func tap(_ code: UInt8, _ modifiers: UInt8) {
        if modifiers != 0 { machine.key(0, modifiers: modifiers, down: true); run(1) }
        machine.key(code, modifiers: modifiers, down: true); run(1)
        machine.key(code, modifiers: modifiers, down: false); run(1)
        if modifiers != 0 { machine.key(0, modifiers: 0, down: false); run(1) }
    }
    func click(x: Int, y: Int, twice: Bool) {
        machine.mouseMove(dx: -4000, dy: -4000); run(30)
        machine.mouseMove(dx: x, dy: y); run(30)
        for _ in 0..<(twice ? 2 : 1) {
            machine.mouseButton(left: true, down: true); run(1)
            machine.mouseButton(left: true, down: false); run(1)
        }
    }
    var shots = 0
    var kept: [UInt8] = []
    for step in (env["MACXT_DF_SCRIPT"] ?? "run:900;text").split(separator: ";") {
        guard failure == nil else { break }
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "run": run(Int(argument) ?? 0)
        case "text":
            shots += 1
            let texts = try screenTexts(machine, savingTo: "\(out)/shot-\(shots).png")
            print("TEXT \(machine.instructions / 1_000_000)M " + texts.map { "\($0.text)@\($0.x),\($0.y)" }.joined(separator: " | "))
        case "zoom":
            let texts = try screenTexts(machine, zoom: argument.split(separator: ",").map { Int($0) ?? 0 })
            print("ZOOM \(machine.instructions / 1_000_000)M " + texts.map { "\($0.text)@\($0.x),\($0.y)" }.joined(separator: " | "))
        case "diff":
            var now = machine.bus.rgbaFrame()
            if let board = machine.bus.dimension?.board { now = DimensionBoard.rgba(vram: board.vram, enabled: board.displayEnabled) }
            if kept.count == now.count {
                let width = machine.bus.screen.width
                var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0
                for pixel in 0..<now.count / 4 where now[pixel * 4] != kept[pixel * 4] || now[pixel * 4 + 1] != kept[pixel * 4 + 1] || now[pixel * 4 + 2] != kept[pixel * 4 + 2] {
                    let x = pixel % width, y = pixel / width
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1
                }
                print("DIFF \(machine.instructions / 1_000_000)M \(argument): \(count) pixels" + (count > 0 ? " in x \(minX)...\(maxX), y \(minY)...\(maxY)" : ""))
            }
            kept = now
        case "trace":
            var tasks: [UInt32: (first: Int, count: Int, last: [String])] = [:]
            let numbers = argument.split(separator: ",").map { Int($0) ?? 0 }
            let end = machine.instructions + numbers[0] * 1_000_000
            let keep = numbers.count > 1 ? numbers[1] : 70
            var wasUser = false, userPC: UInt32 = 0, d0: UInt32 = 0, urp: UInt32 = 0, usp: UInt32 = 0
            var vectors: [Int: Int] = [:]
            var handlers: [UInt32: Int] = [:]
            do {
                let cpu = machine.cpu.m68040
                for vector in (2..<64).reversed() { handlers[(try? machine.bus.longRead(at: cpu.vectorBaseRegister &+ UInt32(vector * 4))) ?? 0] = vector }
                print("TRACE vbr \(String(cpu.vectorBaseRegister, radix: 16)) handlers \(handlers.count)")
            }
            defer { print("TRACE vectors \(vectors.sorted { $0.key < $1.key })") }
            while machine.instructions < end, failure == nil {
                let cpu = machine.cpu.m68040
                let user = cpu.statusRegister & 0x2000 == 0
                if wasUser && !user {
                    let vector = handlers[cpu.programCounter] ?? 0
                    vectors[vector, default: 0] += 1
                    if (32...47).contains(vector) {
                        var entry = tasks[urp] ?? (machine.instructions, 0, [])
                        entry.count += 1
                        func user(_ va: UInt32) -> UInt32 {
                            func long(_ a: UInt32) -> UInt32 { (try? machine.bus.longRead(at: a)) ?? 0 }
                            let e1 = long((urp & 0xFFFF_FE00) + ((va >> 25) & 0x7F) * 4)
                            guard e1 & 2 != 0 else { return 0xBAD1 }
                            let e2 = long((e1 & 0xFFFF_FE00) + ((va >> 18) & 0x7F) * 4)
                            guard e2 & 2 != 0 else { return 0xBAD2 }
                            var e3 = long((e2 & 0xFFFF_FF80) + ((va >> 13) & 0x1F) * 4)
                            if e3 & 3 == 2 { e3 = long(e3 & ~3) }
                            guard e3 & 3 != 0 else { return 0xBAD3 }
                            return long((e3 & 0xFFFF_E000) | (va & 0x1FFF))
                        }
                        var detail = ""
                        if vector == 35, (20...22).contains(d0) {
                            let header = user(usp &+ 4)
                            detail = " hdr\(String(header, radix: 16)) opt\(user(usp &+ 8)) local\(user(header &+ 12)) remote\(user(header &+ 16)) id\(user(header &+ 20))"
                            if d0 == 21 { detail += " tmo\(user(usp &+ 20))" }
                        } else if vector == 36 {
                            detail = " a\(String(user(usp &+ 4), radix: 16)),\(String(user(usp &+ 8), radix: 16))"
                        }
                        entry.last.append("\(machine.instructions / 1000)k t\(vector - 32) \(Int32(bitPattern: d0)) sp\(String(usp >> 12, radix: 16)) pc\(String(userPC, radix: 16))\(detail)")
                        if entry.last.count > keep { entry.last.removeFirst() }
                        tasks[urp] = entry
                    }
                }
                if user { userPC = cpu.programCounter; d0 = cpu[data: 0]; urp = cpu.userRootPointer; usp = cpu[address: 7] }
                wasUser = user
                do { try machine.run(instructions: 1) } catch { failure = "\(error)" }
            }
            for (key, entry) in tasks.sorted(by: { $0.value.first < $1.value.first }) {
                print("TRACE urp \(String(key, radix: 16)) first \(entry.first / 1000)k count \(entry.count): " + entry.last.joined(separator: " | "))
            }
        case "snd":
            let numbers = argument.split(separator: ",").map { Int($0) ?? 0 }
            let end = machine.instructions + numbers[0] * 1_000_000
            var last = "", lines = 0
            while machine.instructions < end, failure == nil {
                func long(_ a: UInt32) -> String { String((try? machine.bus.longRead(at: a)) ?? 0xDEAD, radix: 16) }
                let now = "kms \(long(0x0200_E000)) csr \(long(0x0200_0040)) next \(long(0x0200_4040)) limit \(long(0x0200_4044)) start \(long(0x0200_4048)) stop \(long(0x0200_404C)) ints \(long(0x0200_7000)) mask \(long(0x0200_7800))"
                if now != last, lines < numbers[1] { print("SND \(machine.instructions / 1000)k \(now)"); lines += 1 }
                last = now
                do { try machine.run(instructions: 500) } catch { failure = "\(error)" }
            }
        case "emu":
            let emulator = Emulator(machine: machine)
            emulator.start()
            let deadline = Date().addingTimeInterval(Double(argument) ?? 10)
            while emulator.latest().failure == nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            let snapshot = emulator.latest()
            emulator.stop()
            Thread.sleep(forTimeInterval: 0.2)
            print("EMU failure=\(snapshot.failure ?? "none") equalsPowerDown=\(snapshot.failure == String(describing: RTCSerial.Unsupported.powerDown)) at \(snapshot.instructions / 1_000_000)M")
        case "audioreset":
            drain()
            audio.removeAll(keepingCapacity: true)
        case "dsp":
            let dsp = machine.bus.dspBoard.dsp
            print("DSP running=\(dsp.isRunning) pc=\(dsp.programCounter) compiled=\(dsp.compiledWords)")
        case "audio":
            drain()
            let nonzero = audio.filter { $0 != 0 }.count
            let peak = audio.map { abs(Int($0)) }.max() ?? 0
            print("AUDIO \(machine.instructions / 1_000_000)M samples \(audio.count) nonzero \(nonzero) peak \(peak)")
            audio.withUnsafeBufferPointer { _ = FileManager.default.createFile(atPath: "\(out)/audio.raw", contents: Data(buffer: $0)) }
            #expect(nonzero > 0)
            if let reference = env["MACXT_DF_AUDIO_REFERENCE"] {
                let expected = try Data(contentsOf: URL(fileURLWithPath: reference))
                #expect(audio.withUnsafeBufferPointer { Data(buffer: $0) } == expected)
            }
        case "reset":
            do { try machine.reset() } catch { failure = "reset: \(error)" }
        case "type":
            for character in argument {
                let lower = Character(character.lowercased())
                guard let code = codes[lower] else { print("NO KEY for \(character)"); continue }
                tap(code, character.isUppercase ? 0x02 : 0)
            }
        case "key":
            let fields = argument.split(separator: "+").map { UInt8($0, radix: 16) ?? 0 }
            tap(fields[0], fields.count > 1 ? fields[1] : 0)
        case "zclick":
            let fields = argument.split(separator: "@").map(String.init)
            if let found = try screenTexts(machine, zoom: fields[1].split(separator: ",").map { Int($0) ?? 0 }).first(where: { $0.text.contains(fields[0]) }) {
                print("CLICK \(fields[0]) at \(found.x),\(found.y)")
                click(x: found.x, y: found.y, twice: false)
            } else { print("CLICK: no \(fields[0]) in the zoomed part") }
        case "click", "dclick":
            let texts = try screenTexts(machine)
            if let found = texts.last(where: { $0.text == argument }) ?? texts.first(where: { $0.text.contains(argument) }) {
                print("CLICK \(argument) at \(found.x),\(found.y)")
                click(x: found.x, y: found.y, twice: parts[0] == "dclick")
            } else { print("CLICK: no \(argument) on screen") }
        case "at", "dat":
            let xy = argument.split(separator: ",").map { Int($0) ?? 0 }
            click(x: xy[0], y: xy[1], twice: parts[0] == "dat")
        case "klog":
            let ram = machine.bus.ram
            for base in [0x1FF_E100, 0x3FF_E100, 0x7FF_E100] where base + 0x1000 < ram.count
                && ram[base..<base + 4].elementsEqual([0x00, 0x06, 0x30, 0x61]) {
                print("KLOG " + String(decoding: ram[base + 12..<base + 0x100C].filter { $0 != 0 }, as: UTF8.self)
                    .replacingOccurrences(of: "\n", with: " ¶ ").suffix(1500))
            }
        default: print("UNKNOWN step \(step)")
        }
    }
    #expect(failure == nil)
    print(String(format: "END %dM PC=$%08X failure=%@", machine.instructions / 1_000_000, machine.cpu.programCounter, failure ?? "none"))
    if failure != nil {
        let texts = try screenTexts(machine, savingTo: "\(out)/failure.png")
        print("TEXT at failure " + texts.map { "\($0.text)@\($0.x),\($0.y)" }.joined(separator: " | "))
        let r = machine.cpu.registerSnapshot
        print("REGS D=" + r.data.map { String($0, radix: 16) }.joined(separator: ",") + " A=" + r.address.map { String($0, radix: 16) }.joined(separator: ",") + " SR=" + String(r.status, radix: 16))
    }
}

