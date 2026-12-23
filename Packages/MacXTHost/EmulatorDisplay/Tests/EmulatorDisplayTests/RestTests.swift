import MetalKit
import Testing
@testable import EmulatorDisplay

/// The display's refreshes are made by hand here: `draw` is what one calls.
@MainActor @Test func drawingRestsWhileThePictureStandsStill() async throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()), width: 4, height: 4)
    let view = MTKView(frame: CGRect(x: 0, y: 0, width: 4, height: 4), device: renderer.device)
    (view.isPaused, view.colorPixelFormat) = (true, .bgra8Unorm)
    view.isPaused = false
    var looks = 0
    renderer.onRefresh = { looks += 1 }
    func still(_ seconds: Double) async throws {
        for _ in 0..<Int(seconds / 0.02) where !renderer.isResting.withLock({ $0 }) { renderer.draw(in: view); try await Task.sleep(for: .milliseconds(20)) }
    }
    // A view that is not to rest never does.
    try await still(0.5)
    #expect(!renderer.isResting.withLock { $0 } && !view.isPaused && renderer.stages.committed == 1)
    renderer.restingView = view
    try await still(0.02)
    #expect(!renderer.isResting.withLock { $0 })
    try await still(1)
    #expect(renderer.isResting.withLock { $0 } && view.isPaused && renderer.stages.committed == 1)
    // A picture wakes it, and is drawn.
    let before = looks
    renderer.upload([UInt8](repeating: 9, count: 64), width: 4, height: 4)
    #expect(!renderer.isResting.withLock { $0 } && !view.isPaused && looks == before)
    try await still(1)
    #expect(renderer.isResting.withLock { $0 } && renderer.stages.committed == 2)
    // One that comes at the last look, when it has just gone to rest, is not missed.
    renderer.wake()
    var isLast = true
    renderer.onRefresh = { [weak renderer] in
        guard isLast, renderer?.isResting.withLock({ $0 }) == true else { return }
        isLast = false
        renderer?.upload([UInt8](repeating: 7, count: 64), width: 4, height: 4)
    }
    for _ in 0..<20 { renderer.draw(in: view); try await Task.sleep(for: .milliseconds(20)) }
    #expect(renderer.stages.committed == 3)
}
