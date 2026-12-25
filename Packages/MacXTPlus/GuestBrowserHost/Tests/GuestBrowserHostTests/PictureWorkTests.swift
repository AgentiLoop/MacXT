import AppKit
import Foundation
import os
import Testing
@testable import GuestBrowserHost

private typealias Photograph = WebFrameEncoder.Photograph

/// Every value of a channel at every threshold and level, against the division it stands for.
@Test func ditheringIsExactForEveryValue() {
    let bayer = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
    var ramp: [UInt8] = []
    for x in 0..<1024 {
        let value = UInt8(x / 4)
        ramp += [value, 255 - value, value, 0]
    }
    let encoder = WebFrameEncoder(width: 1024, height: 1, depth: .thousands)
    for top in -4..<4 {
        let line = ramp.withUnsafeBufferPointer { encoder.converted($0, top: top) }
        for x in 0..<1024 {
            let bias = 16 * bayer[top & 3][x & 3] + 8
            func level(_ value: Int, _ most: Int) -> Int { min(most, (value * most + bias) / 255) }
            let red = level(x / 4, 31), green = level(255 - x / 4, 63)
            #expect(line[x * 2] == UInt8(red << 3 | green >> 3) && line[x * 2 + 1] == UInt8((green & 7) << 5 | red))
        }
    }
}

/// A photograph seen before is not worked on, but only if the guest still shows what was made of it.
@Test func aPhotographSeenBeforeChangesNothing() {
    var encoder = WebFrameEncoder(width: 40, height: 30, depth: .color)
    let pixels = (0..<40 * 30 * 4).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    let first = encoder.update(to: Photograph(pixels: pixels, top: 0, smoothing: 50), scrolled: 0)
    #expect(!first.isEmpty)
    #expect(encoder.update(to: Photograph(pixels: pixels + [], top: 0, smoothing: 50), scrolled: 0).isEmpty)
    // The same pixels otherwise treated are another picture.
    #expect(!encoder.update(to: Photograph(pixels: pixels, top: 0, smoothing: 100), scrolled: 0).isEmpty)
    #expect(!encoder.update(to: Photograph(pixels: pixels, top: 1, smoothing: 100), scrolled: 0).isEmpty)
    // Another picture in between, or none any more.
    _ = encoder.update(to: Photograph(pixels: pixels, top: 0, smoothing: 50), scrolled: 0)
    _ = encoder.update(to: [UInt8](repeating: 0, count: encoder.rowBytes * 30))
    #expect(encoder.update(to: Photograph(pixels: pixels, top: 0, smoothing: 50), scrolled: 0) == {
        var other = WebFrameEncoder(width: 40, height: 30, depth: .color)
        _ = other.update(to: [UInt8](repeating: 0, count: other.rowBytes * 30))
        return other.update(to: Photograph(pixels: pixels, top: 0, smoothing: 50), scrolled: 0)
    }())
    encoder.invalidate()
    #expect(encoder.update(to: Photograph(pixels: pixels, top: 0, smoothing: 50), scrolled: 0) == first)
}

/// A page of one colour, through the whole service, WebKit included. The window changes its size
/// while pictures are being made: what comes after the last change is of that size and covers the
/// window. An older WebBrowser asks for other colors meanwhile and is told those it said hello with.
@MainActor @Test func aWindowThatChangesWhilePicturesAreMadeGetsAWholeNewOne() async throws {
    let service = WebBrowserService(home: "data:text/html,<body style='background:rgb(255,0,0)'>")
    let sent = OSAllocatedUnfairLock<[UInt8]>(initialState: [])
    service.opened(send: { data in sent.withLock { $0 += data } }, close: {})
    defer { service.closed() }
    func say(_ letter: String, _ bytes: [UInt8] = []) { service.received(Data(Array(letter.utf8) + bytes)) }
    say("H", [0, 200, 0, 150, 12])
    for step in 0..<20 {
        say("S", [0, UInt8(100 + step * 5), 0, 100])
        say("D", [step % 2 == 0 ? 24 : 16])
        say("A")
        try await Task.sleep(for: .milliseconds(7))
    }
    say("D", [8])
    say("S", [0, 120, 0, 90])
    // Everything up to the answer to the last colors asked for is of the time before.
    var pixels = 0
    for _ in 0..<400 where pixels < 120 * 90 {
        try await Task.sleep(for: .milliseconds(20))
        say("A")
        pixels = 0
        let received = sent.withLock { $0 }
        guard let last = received.lastIndex(where: { $0 == UInt8(ascii: "b") }) else { continue }
        #expect(received[last + 1] == 12)
        var at = last + 2
        func word(_ offset: Int) -> Int { Int(received[at + offset]) << 8 | Int(received[at + offset + 1]) }
        while at < received.count {
            switch received[at] {
            case UInt8(ascii: "r"):
                // Never of another window's size. Red, packed or not, once the page is there: white before.
                #expect(word(1) + word(5) <= 120 && word(3) + word(7) <= 90)
                let data = received[at + 14..<at + 14 + (word(10) << 16 | word(12))]
                if data.contains(0xF0) { pixels += word(5) * word(7) }
                at += 14 + (word(10) << 16 | word(12))
            case UInt8(ascii: "t"), UInt8(ascii: "u"), UInt8(ascii: "s"): at += 3 + word(1)
            case UInt8(ascii: "v"): at += 13
            case UInt8(ascii: "n"), UInt8(ascii: "c"): at += 3
            case UInt8(ascii: "p"): at += 2
            case UInt8(ascii: "e"): at += 1
            default: Issue.record("unknown message \(received[at])"); return
            }
        }
    }
    #expect(pixels >= 120 * 90)
}
