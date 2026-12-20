import AppKit
import GuestScreen
import MetalKit
import Testing
@testable import MacXTCore

@Test func blackPictureDetectionIgnoresPaddingAndUnusedBits() {
    #expect(MetalDisplay.pictureIsBlack([255, 192, 0, 255, 255, 0], format: .gray2, width: 5, height: 2, rowBytes: 3))
    #expect(!MetalDisplay.pictureIsBlack([255, 128], format: .gray2, width: 5, height: 1, rowBytes: 2))
    #expect(MetalDisplay.pictureIsBlack([0, 15, 255, 0, 7, 255], format: .rgb444, width: 1, height: 2, rowBytes: 3))
    #expect(!MetalDisplay.pictureIsBlack([0, 16], format: .rgb444, width: 1, height: 1, rowBytes: 2))
    #expect(MetalDisplay.pictureIsBlack([0, 0, 0, 255, 255, 0, 0, 0, 7], format: .rgbx, width: 1, height: 2, rowBytes: 5))
    #expect(!MetalDisplay.pictureIsBlack([0, 1, 0, 0], format: .rgba, width: 1, height: 1, rowBytes: 4))
}

@Test @MainActor func blankGuestPictureRestoresHostCursorWithoutMouseMovement() throws {
    let renderer = try MetalDisplay(device: try #require(MTLCreateSystemDefaultDevice()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = GuestView(frame: window.contentView!.bounds, device: renderer.device)
    view.isPaused = true
    window.contentView = view
    renderer.onPictureAvailabilityChange = { [weak view] in view?.hasGuestPicture = $0 }
    defer { view.releaseInput(); window.contentView = nil }
    let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 160, y: 120),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0))
    var inputs: [String] = []
    view.onInput = { inputs.append("\($0)") }
    #expect(!renderer.hasGuestPicture)
    view.mouseEntered(with: event)
    #expect(!view.hostCursorHidden)
    #expect(inputs.isEmpty)

    let size = ScreenSize.standard
    var pixels = [UInt8](repeating: 0, count: size.width * size.height * 4)
    pixels[0] = 128
    renderer.upload(pixels)
    #expect(view.hasGuestPicture)
    view.mouseMoved(with: event)
    #expect(view.hostCursorHidden)
    #expect(inputs.first?.hasPrefix("moveAlone") == true)

    renderer.clearVideo()
    #expect(!view.hostCursorHidden)
    inputs = []
    view.mouseMoved(with: event)
    #expect(!view.hostCursorHidden)
    #expect(inputs.isEmpty)

    renderer.upload(pixels)
    view.mouseMoved(with: event)
    #expect(view.hostCursorHidden)
    #expect(inputs.first?.hasPrefix("moveAlone") == true)
    pixels[0] = 0
    renderer.upload(pixels)
    #expect(!view.hasGuestPicture)
    #expect(!view.hostCursorHidden)

    renderer.upload([UInt8](repeating: 255, count: pixels.count))
    #expect(!view.hasGuestPicture)
    renderer.upload([])
    #expect(!view.hasGuestPicture)
    renderer.upload(board: [], enabled: false, screen: size)
    #expect(!view.hasGuestPicture)
}
