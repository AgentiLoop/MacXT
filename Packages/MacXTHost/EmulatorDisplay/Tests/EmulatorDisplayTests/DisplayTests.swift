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

@MainActor @Test func rendererTurnsGuestVideoMemoryIntoColours() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 2, height: 1)

    // Twelve-bit colour: RRRRGGGG BBBBxxxx, each nibble times 17. The unused nibble is ignored.
    renderer.upload([0xF0, 0x0F, 0x0A, 0xB0], format: .rgb444, width: 2, height: 1, rowBytes: 4)
    #expect(try renderer.renderOffscreen(width: 2, height: 1) == [0, 0, 255, 255, 187, 170, 0, 255])

    // Two bits a pixel from the top of the byte down; 0 is white, 3 black. Five pixels: two bytes.
    renderer.upload([0b00_01_10_11, 0b01_00_00_00], format: .gray2, width: 5, height: 1, rowBytes: 2)
    let shades = try renderer.renderOffscreen(width: 5, height: 1)
    let levels: [UInt8] = [255, 170, 85, 0, 170]
    let expectedShades: [UInt8] = levels.flatMap { shade -> [UInt8] in [shade, shade, shade, 255] }
    #expect(shades == expectedShades)

    // Four bytes a pixel with the fourth not looked at; plain RGBA keeps its alpha.
    renderer.upload([10, 20, 30, 0], format: .rgbx, width: 1, height: 1, rowBytes: 4)
    #expect(try renderer.renderOffscreen(width: 1, height: 1) == [30, 20, 10, 255])
    renderer.upload([10, 20, 30, 0], format: .rgba, width: 1, height: 1, rowBytes: 4)
    #expect(try renderer.renderOffscreen(width: 1, height: 1) == [30, 20, 10, 0])

    #expect(PictureFormat.gray2.rowBytes(width: 1120) == 280 && PictureFormat.gray2.rowBytes(width: 5) == 2)
    #expect(PictureFormat.rgb444.rowBytes(width: 1120) == 2240 && PictureFormat.rgbx.rowBytes(width: 3) == 12)
}

@MainActor @Test func rendererSkipsTheGapBetweenRowsOfVideoMemory() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 1, height: 1)
    // Three rows of two colour pixels, six bytes apart: two bytes of
    // each row are never shown. The last row stops where its pixels do.
    let red: [UInt8] = [0xF0, 0x00], green: [UInt8] = [0x0F, 0x00], blue: [UInt8] = [0x00, 0xF0]
    let gap: [UInt8] = [0xFF, 0xFF]
    let memory: [UInt8] = [red, green, gap, green, blue, gap, blue, red].flatMap { $0 }
    renderer.upload(memory, format: .rgb444, width: 2, height: 3, rowBytes: 6)
    let r: [UInt8] = [0, 0, 255, 255], g: [UInt8] = [0, 255, 0, 255], b: [UInt8] = [255, 0, 0, 255]
    let picture: [UInt8] = [r, g, g, b, b, r].flatMap { $0 }
    #expect(try renderer.renderOffscreen(width: 2, height: 3) == picture)
    // The same with the last gap present.
    renderer.upload(memory + gap, format: .rgb444, width: 2, height: 3, rowBytes: 6)
    #expect(try renderer.renderOffscreen(width: 2, height: 3) == picture)

    // Too few bytes for the last row, or rows closer together than they are long: the
    // picture stays as it was.
    renderer.upload(Array(memory.dropLast()), format: .rgb444, width: 2, height: 3, rowBytes: 6)
    renderer.upload(memory, format: .rgb444, width: 2, height: 3, rowBytes: 3)
    renderer.upload([], format: .gray2, width: 0, height: 0, rowBytes: 0)
    #expect(try renderer.renderOffscreen(width: 2, height: 3) == picture)

    // Shown larger, and in a target of another shape: each pixel a block, black beside the picture.
    let wide = try renderer.renderOffscreen(width: 8, height: 6)
    let black: [UInt8] = [0, 0, 0, 255]
    var expectedWide: [UInt8] = []
    for pair in [[r, g], [g, b], [b, r]] {
        let line: [UInt8] = [black, black, pair[0], pair[0], pair[1], pair[1], black, black].flatMap { $0 }
        expectedWide += line + line
    }
    #expect(wide == expectedWide)
}


/// Padded lines (rowBytes wider than the picture), with and without padding after the last.
@MainActor @Test func rendererSkipsRowPaddingInOneCopy() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 1, height: 3)
    let lines: [[UInt8]] = [[10, 20, 30, 0], [40, 50, 60, 0], [70, 80, 90, 0]]
    let expected: [UInt8] = lines.flatMap { line -> [UInt8] in [line[2], line[1], line[0], 255] }
    let padded: [UInt8] = lines.flatMap { line -> [UInt8] in line + [99, 99, 99, 99] }
    renderer.upload(padded, format: .rgbx, width: 1, height: 3, rowBytes: 8)
    #expect(try renderer.renderOffscreen(width: 1, height: 3) == expected)
    renderer.upload(Array(padded.dropLast(4)), format: .rgbx, width: 1, height: 3, rowBytes: 8)
    #expect(try renderer.renderOffscreen(width: 1, height: 3) == expected)
}

/// An upload of a picture of the layout the renderer already holds replaces only the lines
/// that changed; the result must be what a renderer given that picture alone shows.
@MainActor @Test func rendererReplacesOnlyTheLinesThatChanged() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let width = 5, height = 9
    for (format, rowBytes, tail) in [(PictureFormat.rgbx, 24, true), (.rgbx, 20, false), (.rgb444, 14, true), (.gray2, 2, false), (.gray2, 5, true)] {
        let row = format.rowBytes(width: width)
        // `tail`: the last line is followed by its padding; otherwise the memory stops with its pixels.
        let size = rowBytes * (height - 1) + (tail ? rowBytes : row)
        var seed: UInt32 = 12345
        func noise() -> UInt8 { seed = seed &* 1_664_525 &+ 1_013_904_223; return UInt8(truncatingIfNeeded: seed >> 24) }
        let first = (0..<size).map { _ in noise() }
        func shown(_ bytes: [UInt8]) throws -> [UInt8] {
            let alone = try MetalDisplay(device: device, width: 1, height: 1)
            alone.upload(bytes, format: format, width: width, height: height, rowBytes: rowBytes)
            return try alone.renderOffscreen(width: width, height: height)
        }
        let renderer = try MetalDisplay(device: device, width: 1, height: 1)
        renderer.upload(first, format: format, width: width, height: height, rowBytes: rowBytes)
        #expect(try renderer.renderOffscreen(width: width, height: height) == shown(first))
        var current = first
        // Changes in the first line, the last, a band between them, one line, none, and then
        // everywhere; the same picture twice; and padding changed alone (not shown).
        let changes: [[Int]] = [[0], [height - 1], [3, 4, 5], [6], [], Array(0..<height), []]
        for lines in changes {
            var next = current
            for line in lines {
                for byte in 0..<row { next[line * rowBytes + byte] = noise() }
            }
            renderer.upload(next, format: format, width: width, height: height, rowBytes: rowBytes)
            #expect(try renderer.renderOffscreen(width: width, height: height) == shown(next))
            current = next
        }
        if rowBytes > row {
            var padded = current
            padded[row] ^= 0xFF
            renderer.upload(padded, format: format, width: width, height: height, rowBytes: rowBytes)
            #expect(try renderer.renderOffscreen(width: width, height: height) == shown(current))
        }
        // The lines found are the first and last that differ.
        let more = current.map { $0 ^ 0 }
        #expect(MetalDisplay.changedLines(current, more, row: row, rowBytes: rowBytes, height: height).isEmpty)
        var two = current
        two[2 * rowBytes] ^= 1
        two[7 * rowBytes + row - 1] ^= 1
        #expect(MetalDisplay.changedLines(current, two, row: row, rowBytes: rowBytes, height: height) == 2..<8)
    }
}
