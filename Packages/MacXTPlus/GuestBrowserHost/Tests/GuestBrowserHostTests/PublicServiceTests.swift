import Testing
import GuestBrowserHost

@Test func publicFrameEncoder() {
    let encoder = WebFrameEncoder(width: 4, height: 1, depth: .trueColor)
    #expect(encoder.rowBytes == 16)
}
