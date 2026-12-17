import EmulatorDisplay
import Testing
@testable import MacXTCore

@Test func frameGateWaitsForTheFrameOnTheGPU() {
    let gate = FrameGate()
    #expect(gate.isOpen(now: 0))
    let frame = gate.committed(now: 0)
    #expect(!gate.isOpen(now: 0.5))
    gate.completed(frame)
    #expect(gate.isOpen(now: 0.5))
    #expect(gate.stalledFrames == 0)
}

@Test func frameGateGivesUpAFrameThatNeverEnds() {
    let gate = FrameGate()
    let lost = gate.committed(now: 0)
    #expect(!gate.isOpen(now: 0.99))
    #expect(gate.isOpen(now: 1))
    #expect(gate.stalledFrames == 1)
    // The frames after it are waited for as usual.
    let next = gate.committed(now: 1)
    #expect(!gate.isOpen(now: 1.01))
    gate.completed(next)
    #expect(gate.isOpen(now: 1.01))
    // Its end, reported late, does not open the gate for a frame that is on the GPU.
    let third = gate.committed(now: 2)
    gate.completed(lost)
    #expect(!gate.isOpen(now: 2.01))
    gate.completed(third)
    #expect(gate.isOpen(now: 2.01))
    #expect(gate.stalledFrames == 1)
}

@Test func frameGateStaysClosedLongerEachTimeTheLayerHasNoDrawable() {
    let gate = FrameGate()
    gate.starved(now: 10)
    #expect(!gate.isOpen(now: 10.9))
    #expect(gate.isOpen(now: 11))
    gate.starved(now: 11)
    #expect(!gate.isOpen(now: 12.9))
    #expect(gate.isOpen(now: 13))
    // A frame that ends shows that drawables come back.
    gate.completed(gate.committed(now: 13))
    gate.starved(now: 14)
    #expect(gate.isOpen(now: 15))
}
