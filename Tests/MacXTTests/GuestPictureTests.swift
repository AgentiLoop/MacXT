import Foundation
import GuestScreen
import MetalKit
import NeXTdimension
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The window is given video memory as it lies and the GPU makes the colours. These tests
// hold that to the conversions done on the CPU (`NeXTBus.rgba`, `DimensionBoard.rgba`),
// which stay as the reference: every pixel of every format and screen must agree.

/// Bytes that take every value and do not repeat with the length of a row.
private func noise(_ count: Int, seed: UInt64) -> [UInt8] {
    var state = seed
    return (0..<count).map { _ in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return UInt8(truncatingIfNeeded: state >> 33)
    }
}

/// An RGBA picture as the offscreen render returns it when shown at its own size.
private func asRendered(_ rgba: [UInt8]) -> [UInt8] {
    var out = rgba
    for pixel in stride(from: 0, to: out.count, by: 4) { out.swapAt(pixel, pixel + 2) }
    return out
}

/// What a display with nothing to show looks like (`MetalDisplay.clearVideo`): gray, not black.
private let blankGray: [UInt8] = [85, 85, 85, 255]

/// A blank picture is gray where the guest screen would be; the offscreen render's own clear
/// colour (black) shows where the picture's shape leaves the target uncovered.
private func isBlank(_ pixels: [UInt8], width: Int, height: Int) -> Bool {
    let centre = (height / 2 * width + width / 2) * 4
    return Array(pixels[centre..<centre + 4]) == blankGray && stride(from: 0, to: pixels.count, by: 4).allSatisfy {
        let pixel = Array(pixels[$0..<$0 + 4])
        return pixel == blankGray || pixel == [0, 0, 0, 255]
    }
}
private let blankColor = NSColor(srgbRed: 1.0 / 3, green: 1.0 / 3, blue: 1.0 / 3, alpha: 1)

private struct Board: CustomStringConvertible {
    let color: Bool, turbo: Bool, screen: ScreenSize
    var description: String { "\(color ? "colour" : "grey") \(turbo ? "turbo" : "plain") \(screen.width)x\(screen.height)" }

    static let all: [Board] = [false, true].flatMap { color in
        [false, true].flatMap { turbo in ScreenSize.all.map { Board(color: color, turbo: turbo, screen: $0) } }
    }
}

@Test @MainActor func theGPUMakesTheSamePictureOfVideoMemoryAsTheCPU() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    for (index, board) in Board.all.enumerated() {
        let (width, height) = (board.screen.width, board.screen.height)
        // As the emulator hands it over: the bytes up to the last pixel shown, no more.
        let bytes = BusMemory.pictureBytes(color: board.color, turbo: board.turbo, screen: board.screen)
        let video = noise(bytes, seed: UInt64(index) + 1)
        let reference = NeXTBus.rgba(video: video, color: board.color, turbo: board.turbo, screen: board.screen)

        renderer.upload(video: video, color: board.color, turbo: board.turbo, screen: board.screen)
        let same = try renderer.renderOffscreen(width: width, height: height) == asRendered(reference)
        #expect(same, "\(board) at its own size")

        // With all of video memory behind it the picture is the same.
        renderer.upload(video: video + noise(4096, seed: 99), color: board.color, turbo: board.turbo, screen: board.screen)
        let whole = try renderer.renderOffscreen(width: width, height: height) == asRendered(reference)
        #expect(whole, "\(board) with bytes after the picture")
    }
}

@Test @MainActor func theGPUPictureScalesAndCentresLikeTheCPUOne() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    // Twice the size, and a target wider than the picture (black at both sides).
    let targets = [(2240, 1664), (1120 + 64, 832)]
    for (index, board) in Board.all.enumerated() where board.screen == .standard {
        let bytes = BusMemory.pictureBytes(color: board.color, turbo: board.turbo, screen: board.screen)
        let video = noise(bytes, seed: UInt64(index) + 17)
        for (width, height) in targets {
            renderer.upload(NeXTBus.rgba(video: video, color: board.color, turbo: board.turbo, screen: board.screen),
                            screen: board.screen)
            let reference = try renderer.renderOffscreen(width: width, height: height)
            renderer.upload(video: video, color: board.color, turbo: board.turbo, screen: board.screen)
            let same = try renderer.renderOffscreen(width: width, height: height) == reference
            #expect(same, "\(board) in \(width)x\(height)")
        }
    }
}

@Test @MainActor func theGPUMakesTheSamePictureOfTheBoardsVideoMemoryAsTheCPU() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    for screen in ScreenSize.all {
        let (width, height) = (screen.width, screen.height)
        // The shown part, as the emulator hands it over: whole rows of video memory.
        let vram = noise(DimensionBoard.rowPixels(screen) * 4 * height, seed: UInt64(width))
        renderer.upload(board: vram, enabled: true, screen: screen)
        let reference = DimensionBoard.rgba(vram: vram, enabled: true, screen: screen)
        let same = try renderer.renderOffscreen(width: width, height: height) == asRendered(reference)
        #expect(same, "board \(width)x\(height)")

        // A blanked display is blank gray whatever the memory holds.
        renderer.upload(board: vram, enabled: false, screen: screen)
        let blank = try renderer.renderOffscreen(width: width, height: height)
        #expect(isBlank(blank, width: width, height: height), "blanked board \(width)x\(height)")
    }
}
@Test @MainActor func missingAndWhiteVideoRenderBlank() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    let screen = ScreenSize.standard

    func expectBlank() throws {
        let pixels = try renderer.renderOffscreen(width: 16, height: 12)
        #expect(isBlank(pixels, width: 16, height: 12))
    }
    renderer.clearVideo()
    try expectBlank()
    for color in [false, true] {
        let count = BusMemory.pictureBytes(color: color, turbo: false, screen: screen)
        let white = [UInt8](repeating: color ? 0xFF : 0, count: count)
        renderer.upload(video: white, color: color, turbo: false, screen: screen)
        try expectBlank()
        renderer.upload(video: [], color: color, turbo: false, screen: screen)
        try expectBlank()
        renderer.upload(video: Array(white.dropLast()), color: color, turbo: false, screen: screen)
        try expectBlank()
    }
    let rgba = [UInt8](repeating: 255, count: screen.width * screen.height * 4)
    renderer.upload(rgba, screen: screen)
    try expectBlank()
    let vram = [UInt8](repeating: 255, count: DimensionBoard.rowPixels(screen) * screen.height * 4)
    renderer.upload(board: vram, enabled: true, screen: screen)
    try expectBlank()
    renderer.upload(board: [], enabled: false, screen: screen)
    try expectBlank()
    // One black pixel makes this a real picture, not a blank white frame.
    var video = [UInt8](repeating: 0, count: BusMemory.pictureBytes(color: false, turbo: false, screen: screen))
    video[0] = 0xC0
    renderer.upload(video: video, color: false, turbo: false, screen: screen)
    #expect(try renderer.renderOffscreen(width: screen.width, height: screen.height)
            == asRendered(NeXTBus.rgba(video: video)))
    renderer.upload(video: [], color: false, turbo: false, screen: screen)
    try expectBlank()
}

@Test @MainActor func guestWindowBackgroundIsBlankGrayWithoutVideo() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    let view = GuestView(frame: window.contentView!.bounds, device: MTLCreateSystemDefaultDevice())
    view.isPaused = true
    window.contentView = view
    #expect(window.backgroundColor == blankColor)
    #expect(view.layer?.backgroundColor == blankColor.cgColor)
    #expect(view.layer?.isOpaque == true)
    window.contentView = nil
}

// MACXT_PICTURE_BENCHMARK=1 swift test -c release --filter pictureHandoverBenchmark
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_PICTURE_BENCHMARK"] == "1")) @MainActor
func pictureHandoverBenchmark() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    func time(_ rounds: Int, _ body: () -> Void) -> Double {
        var best = Double.infinity
        for _ in 0..<5 {
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<rounds { body() }
            best = min(best, (ProcessInfo.processInfo.systemUptime - start) / Double(rounds))
        }
        return best * 1000
    }
    for board in [Board(color: true, turbo: true, screen: .hd), Board(color: true, turbo: false, screen: .standard),
                  Board(color: false, turbo: false, screen: .standard)] {
        let video = noise(BusMemory.pictureBytes(color: board.color, turbo: board.turbo, screen: board.screen), seed: 5)
        let onCPU = time(100) {
            renderer.upload(NeXTBus.rgba(video: video, color: board.color, turbo: board.turbo, screen: board.screen),
                            screen: board.screen)
        }
        let onGPU = time(100) {
            renderer.upload(video: video, color: board.color, turbo: board.turbo, screen: board.screen)
        }
        print(String(format: "PICTURE %@: converted on the CPU and uploaded %.3f ms, uploaded as it lies %.3f ms",
                     board.description, onCPU, onGPU))
    }
    for screen in ScreenSize.all {
        let vram = noise(DimensionBoard.rowPixels(screen) * 4 * screen.height, seed: 6)
        let onCPU = time(100) { renderer.upload(DimensionBoard.rgba(vram: vram, enabled: true, screen: screen), screen: screen) }
        let onGPU = time(100) { renderer.upload(board: vram, enabled: true, screen: screen) }
        print(String(format: "PICTURE board %dx%d: converted on the CPU and uploaded %.3f ms, uploaded as it lies %.3f ms",
                     screen.width, screen.height, onCPU, onGPU))
    }
}
