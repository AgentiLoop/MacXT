import MetalKit
import Testing
@testable import EmulatorDisplay

private func plain(_ level: UInt8) -> [UInt8] { [UInt8](repeating: level, count: 8 * 8 * 4) }
private func shown(_ level: UInt8) -> [UInt8] { (0..<64).flatMap { _ in [level, level, level, 255] } }

/// A frame that the GPU has not finished goes on seeing the picture it was made with, however
/// many come after it. (Frames not yet committed stand for a GPU that is slow.)
@MainActor @Test func aFrameKeepsItsPictureWhileOthersCome() throws {
    let display = try MetalDisplay(device: #require(MTLCreateSystemDefaultDevice()), width: 8, height: 8)
    var frames: [(level: UInt8, target: any MTLTexture, command: any MTLCommandBuffer)] = []
    for level: UInt8 in [10, 20, 30, 40] {
        display.upload(plain(level), format: .rgbx, width: 8, height: 8, rowBytes: 32)
        let (target, pass) = try display.offscreenTarget(width: 8, height: 8)
        frames.append((level, target, try display.frame(in: pass, width: 8, height: 8)))
    }
    display.upload(plain(50), format: .rgbx, width: 8, height: 8, rowBytes: 32)
    for frame in frames { frame.command.commit() }
    for frame in frames {
        frame.command.waitUntilCompleted()
        #expect(MetalDisplay.bytes(of: frame.target) == shown(frame.level))
    }
    #expect(try display.renderOffscreen(width: 8, height: 8) == shown(50))
}

/// In the usual course no memory is asked for: pictures take turns in two places, or stay in
/// one while no frame is under way, and a smaller one fits where a larger was.
@MainActor @Test func picturesTakeTurnsInTwoPlaces() throws {
    let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
    let memory = try #require(PictureMemory(device: device, width: 8, height: 8))
    let whole = try #require(PictureLayout(.rgbx, width: 8, height: 8, stride: 32, byteCount: 256))
    let small = try #require(PictureLayout(.gray2, width: 5, height: 3, stride: 9, byteCount: 20))
    let first = ObjectIdentifier(memory.buffer)
    func take(_ layout: PictureLayout) -> ObjectIdentifier {
        #expect(plain(9).withUnsafeBytes { memory.take($0, layout) })
        return ObjectIdentifier(memory.buffer)
    }
    #expect(take(whole) == first && take(small) == first && take(whole) == first)
    var places = Set([first])
    for _ in 0..<20 {
        let frame = try #require(queue.makeCommandBuffer())
        memory.isRead(by: frame)
        let before = ObjectIdentifier(memory.buffer)
        #expect(take(whole) != before)
        places.insert(ObjectIdentifier(memory.buffer))
        frame.commit()
        frame.waitUntilCompleted()
    }
    #expect(places.count == 2)
}

@MainActor @Test func aDisplayNeedsAPictureThatCanBe() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    for (width, height) in [(0, 1), (1, 0), (-1, 5), (.max, .max), (.max, 2), (1 << 31, 1 << 31), (70_000, 70_000)] {
        #expect(throws: DisplayError.self) { try MetalDisplay(device: device, width: width, height: height) }
    }
}
