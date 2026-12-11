import Testing
import MetalKit
import EmulatorDisplay

@Test func frameGateTimeoutAndLateCompletion() {
    let gate = FrameGate()
    let first = gate.committed(now: 0)
    #expect(!gate.isOpen(now: 0.9))
    #expect(gate.isOpen(now: 1))
    let second = gate.committed(now: 1)
    gate.completed(first, error: "late")
    #expect(!gate.isOpen(now: 1.1))
    gate.completed(second)
    #expect(gate.isOpen(now: 1.2))
    let stages = gate.adding(to: DrawingStages(draws: 7, committed: 2))
    #expect(stages.draws == 7 && stages.finished == 2 && stages.errors == 1)
    #expect(stages.givenUp == 1 && stages.lastError == "late")
}

@Test func frameGateBacksOffAfterDrawableStarvation() {
    let gate = FrameGate()
    gate.starved(now: 0)
    #expect(!gate.isOpen(now: 0.5))
    #expect(gate.isOpen(now: 1))
    gate.starved(now: 1)
    #expect(!gate.isOpen(now: 2))
    #expect(gate.isOpen(now: 3))
    gate.completed(gate.committed(now: 3))
    gate.starved(now: 3)
    #expect(gate.isOpen(now: 4))
}

@MainActor @Test func rendererUploadsAndResizesRGBA() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 2, height: 1)
    renderer.upload([255, 0, 0, 255, 0, 255, 0, 255], width: 2, height: 1)
    #expect(try renderer.renderOffscreen(width: 2, height: 1) == [0, 0, 255, 255, 0, 255, 0, 255])
    renderer.upload([0, 0, 255, 255], width: 1, height: 1)
    #expect(try renderer.renderOffscreen(width: 1, height: 1) == [255, 0, 0, 255])
}
