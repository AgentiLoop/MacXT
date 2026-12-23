import CryptoKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// NeXTSTEP 3.3's own programs use the DSP: a program of ours (Guest/DSPArrays, built by the
// guest's asm56000 and cc) does array arithmetic, sndcompress compresses a sound, and the Music
// Kit's playscore plays two notes. The results are checked against arithmetic done here.
//
// MACXT_DSP_HD: a NeXTSTEP 3.3 disk with the Developer tools (it is copied, never changed).
// MACXT_DSP_ROM, MACXT_DSP_TURBO_ROM: Rev 2.5 v66 and Rev 3.3 v74; one is enough.
//   swift test -c release --filter guestUsesTheDSP

private let environment = ProcessInfo.processInfo.environment
private let one = Double(1 << 23), amplitude = 0.2

private let score = """
    info samplingRate:44100; part p; p synthPatch:"Fm1i" synthPatchCount:2; BEGIN; t 0;
    p (2) freq:200 amp:\(amplitude) cRatio:5 m1Ratio:1 m1Ind1:0.4;
    p (2) freq:660 amp:\(amplitude) cRatio:1 m1Ratio:1 m1Ind1:0; t 3; END;

    """

/// The last sound buffers are still playing when playscore returns.
private let steps = """
    exec > log 2>&1
    /usr/etc/nmserver -nonet; kl_util -a /usr/lib/kern_loader/Audio/audio_reloc
    asm56000 -A -Barrays.lod arrays.asm && cc -O -o arrays arrays.c; echo BUILT $?
    ./arrays arrays.lod input output; echo ARRAYS $?
    sndcompress /NextLibrary/Sounds/Rooster.snd rooster; echo COMPRESSED $?
    playscore a.score; echo PLAYED $?
    sleep 3
    tar cf /dev/rfd0b log output rooster
    sync; halt -p

    """

/// A tar archive (ustar), as it lies on the floppy disk from its first sector on.
private enum Tar {
    static func archive(_ files: [(String, Data)]) -> Data {
        var tar = Data()
        for (name, contents) in files {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, at: Int) { header.replaceSubrange(at..<(at + text.utf8.count), with: text.utf8) }
            put(name, at: 0); put("0000644", at: 100); put("0000000", at: 108); put("0000000", at: 116)
            put(String(format: "%011o", contents.count), at: 124); put("00000000000", at: 136)
            put("        0", at: 148); put("ustar", at: 257); put("00", at: 263)
            put(String(format: "%06o\0 ", header.reduce(0) { $0 + Int($1) }), at: 148)
            tar += Data(header) + contents + Data(count: -contents.count & 511)
        }
        return tar + Data(count: 1024)
    }

    static func files(in tar: Data) -> [String: Data] {
        var files: [String: Data] = [:], at = 0
        func text(_ from: Int, _ count: Int) -> String {
            String(decoding: tar[(at + from)..<(at + from + count)].prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        while at + 512 <= tar.count, tar[at] != 0, let size = Int(text(124, 12), radix: 8), at + 512 + size <= tar.count {
            files[text(0, 100)] = Data(tar[(at + 512)..<(at + 512 + size)])
            at += 512 + (size + 511) & ~511
        }
        return files
    }
}

/// The sine wave of one frequency in a sound, by its amplitude (Hann window).
private func level(of frequency: Double, in samples: ArraySlice<Int16>) -> Double {
    var real = 0.0, imaginary = 0.0
    for (index, sample) in samples.enumerated() {
        let value = Double(sample) * (0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(samples.count)))
        let angle = 2 * .pi * frequency * Double(index) / 44_100
        real += value * cos(angle)
        imaginary += value * sin(angle)
    }
    return hypot(real, imaginary) * 4 / Double(samples.count)
}

@MainActor @Test(.enabled(if: environment["MACXT_DSP_HD"] != nil), .serialized,
                 arguments: MachineType.allCases.filter { environment[$0.isTurbo ? "MACXT_DSP_TURBO_ROM" : "MACXT_DSP_ROM"] != nil })
func guestUsesTheDSP(board: MachineType) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-dsp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let disk = folder.appendingPathComponent("hd.img"), floppy = folder.appendingPathComponent("floppy.img")
    let script = folder.appendingPathComponent("script"), sound = folder.appendingPathComponent("sound.wav")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: try #require(environment["MACXT_DSP_HD"])), to: disk)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: disk.path)

    // x and y stay within 0.7, so that no value of the transform leaves the circle of radius 1.
    var seed: UInt32 = 56001
    func random(_ limit: Double) -> Int {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Int((Double(seed) / Double(UInt32.max) * 2 - 1) * limit * one)
    }
    let taps = (0..<32).map { _ in random(1.0 / 32) }
    let x = (0..<256).map { _ in random(0.7) }, y = (0..<256).map { _ in random(0.7) }
    var input = Data()
    for value in taps + x + y { withUnsafeBytes(of: UInt32(value & 0xFF_FFFF).bigEndian) { input.append(contentsOf: $0) } }

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Guest/DSPArrays")
    let archive = Tar.archive([("arrays.c", try Data(contentsOf: sources.appendingPathComponent("arrays.c"))),
                               ("arrays.asm", try Data(contentsOf: sources.appendingPathComponent("arrays.asm"))),
                               ("input", input), ("a.score", Data(score.utf8)), ("go", Data(steps.utf8))])
    try (archive + Data(count: 1_474_560 - archive.count)).write(to: floppy)

    let keys: [Character: String] = ["t": "48", "a": "39", "r": "45", " ": "38", "x": "32", "f": "3c", "/": "30", "d": "3b", "e": "44",
                                     "v": "34", "0": "20", "b": "35", ";": "2c", "s": "3a", "h": "40", "g": "3d", "o": "07", "\n": "2a"]
    // A turbo board's guest loses the first key.
    let typed = try "\ntar xf /dev/rfd0b; sh go\n".map { "key \(try #require(keys[$0]))\nwait 50\n" }.joined()
    try ("wait 60000\n" + typed + "wait 300000\n").write(to: script, atomically: true, encoding: .utf8)

    let rom = try #require(environment[board.isTurbo ? "MACXT_DSP_TURBO_ROM" : "MACXT_DSP_ROM"])
    let run = try Windowless(arguments: ["MacXT", "--windowless", "--rom", rom, "--hd", disk.path, "--no-cd-drive", "--floppy", floppy.path,
                                         "--boot-command", "sd -s", "--clock", "800000000", "--jit", "--script", script.path,
                                         "--sound-output", sound.path]
                                        + (board.isTurbo ? ["--turbo"] : []) + (board.isColor ? ["--color"] : []))
    #expect(run.run() == .poweredOff)
    let files = Tar.files(in: try Data(contentsOf: floppy))
    let log = String(decoding: files["log"] ?? Data(), as: UTF8.self)
    for step in ["BUILT", "ARRAYS", "COMPRESSED", "PLAYED"] { #expect(log.contains("\(step) 0"), "\(log)") }

    // The arrays, in units of the DSP's last bit.
    let words = [UInt8](files["output"] ?? Data())
    try #require(words.count == 1026 * 4)
    let results = (0..<1026).map { at in
        Int(Int32(bitPattern: words[(at * 4)..<(at * 4 + 4)].reduce(0) { $0 << 8 | UInt32($1) } << 8) >> 8)
    }
    func error(_ part: Int, _ exact: (Int) -> Double) -> Double {
        (0..<256).map { abs(Double(results[part * 256 + $0]) - exact($0)) }.max()!
    }
    func transform(_ line: Int) -> (real: Double, imaginary: Double) {
        var sum = (real: 0.0, imaginary: 0.0)
        for index in 0..<256 {
            let angle = -2 * Double.pi * Double(index * line % 256) / 256
            sum.real += Double(x[index]) * cos(angle) - Double(y[index]) * sin(angle)
            sum.imaginary += Double(x[index]) * sin(angle) + Double(y[index]) * cos(angle)
        }
        return (sum.real / 256, sum.imaginary / 256)
    }
    let products = error(0) { Double(x[$0]) * Double(y[$0]) / one }
    let filtered = error(1) { at in (0...min(31, at)).reduce(0) { $0 + Double(taps[$1]) * Double(x[at - $1]) } / one }
    let real = error(2) { transform($0).real }, imaginary = error(3) { transform($0).imaginary }
    print("DSP \(board.rawValue): errors", products, filtered, real, imaginary)
    #expect(products <= 0.5 && filtered <= 0.5)
    #expect(real <= 4 && imaginary <= 4)
    let largest = x.indices.max { abs(x[$0]) < abs(x[$1]) }!
    #expect(results[1024] == x[largest] && results[1025] == largest)

    // What two independent DSP cores, MacXT's and MacXT2's, made of this sound.
    let compressed = files["rooster"] ?? Data()
    print("DSP \(board.rawValue): compressed", compressed.count, Insecure.MD5.hash(data: compressed).map { String(format: "%02x", $0) }.joined())
    #expect(Insecure.MD5.hash(data: compressed).map { String(format: "%02x", $0) }.joined() == "208487f3afd9a01b5679a3e907384744")

    // The notes, each panned to the middle. The first has its carrier at 1000 Hz and side bands
    // 200 Hz apart whose levels are Bessel functions of the index; the second is a plain sine. The
    // index is 2: the Music Kit was measured to multiply m1Ind1 by carrier over modulator, 5.
    let samples = try Data(contentsOf: sound).dropFirst(44).withUnsafeBytes { bytes in
        stride(from: 0, to: bytes.count, by: 4).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)) }
    }
    let first = try #require(samples.firstIndex { abs(Int($0)) > 20 }), last = try #require(samples.lastIndex { abs(Int($0)) > 20 })
    #expect(abs(Double(last - first) / 44.1 - 2000) < 5)
    let middle = samples[(first + 20_000)..<(first + 42_050)], full = amplitude * 32768 * 0.5.squareRoot()
    for (frequency, share) in [(660.0, 1.0), (1000, 0.22389), (1200, 0.57672), (800, 0.57672), (1400, 0.35283), (600, 0.35283), (1600, 0.12894)] {
        let measured = level(of: frequency, in: middle)
        print("DSP \(board.rawValue): \(Int(frequency)) Hz", measured, "expected", share * full)
        #expect(abs(measured - share * full) < 10)
    }
}
