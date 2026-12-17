import Testing
@testable import EmulatorAudio

/// The block-copying ring against a plain array queue, through random appends (odd sizes
/// included, and overflowing ones), renders and takes that wrap around the ring.
@Test func soundBufferMatchesASimpleQueue() {
    var generator = SystemRandomNumberGenerator()
    let buffer = SoundBuffer()
    var model: [Int16] = []
    let capacity = SoundBuffer.rate * 2
    var left = [Float](repeating: 1, count: 4096), right = left
    for step in 0..<3000 {
        switch Int.random(in: 0..<3, using: &generator) {
        case 0:
            let input = (0..<Int.random(in: 0...(step % 50 == 0 ? 100_000 : 3001), using: &generator)).map { _ in
                Int16.random(in: .min ... .max, using: &generator)
            }
            model += input
            if model.count > capacity { model.removeFirst(model.count - capacity) }
            buffer.append(input)
        case 1:
            let frames = Int.random(in: 0...1500, using: &generator)
            let taken = buffer.take(frames: frames)
            let amount = min(frames * 2, model.count)
            #expect(taken == Array(model.prefix(amount)))
            model.removeFirst(amount)
        default:
            let frames = Int.random(in: 0...4096, using: &generator)
            let before = model
            let pending = buffer.pendingFrames
            #expect(pending == model.count / 2)
            buffer.render(left: &left, right: &right, frames: frames)
            let played = pending - buffer.pendingFrames
            for index in 0..<played {
                #expect(left[index] == Float(before[2 * index]) / 32768)
                #expect(right[index] == Float(before[2 * index + 1]) / 32768)
            }
            for index in played..<frames { #expect(left[index] == 0 && right[index] == 0) }
            model.removeFirst(played * 2)
        }
    }
}
