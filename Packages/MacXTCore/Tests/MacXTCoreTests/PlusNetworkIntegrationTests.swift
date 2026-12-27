import Testing
import GuestBrowserHost
import UserModeNetwork
@testable import MacXTCore

@Test func publicBrowserServiceRegistration() {
    let network = UserNetwork(nameServer: "127.0.0.1")
    network.addService(port: WebBrowserProtocol.port) { WebBrowserService() }
    network.stop()
    let encoder = WebFrameEncoder(width: 4, height: 1, depth: .trueColor)
    #expect(encoder.rowBytes == 16)
}
