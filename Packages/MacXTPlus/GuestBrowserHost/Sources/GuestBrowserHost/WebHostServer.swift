// `--web-host`: the service run on its own, outside an emulator.
// From CLEANROOM_II.md, section 4.11.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import Foundation
import Network
import UserModeNetwork

// MARK: - Stand-alone server

/// Serves the guest browser on 127.0.0.1:3333 without an emulator, for development.
@MainActor
public enum WebHostServer {
    public static func run() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard let port = NWEndpoint.Port(rawValue: WebBrowserProtocol.port) else {
            print("MacXT: invalid web browser port \(WebBrowserProtocol.port)")
            exit(1)
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        guard let listener = try? NWListener(using: parameters) else {
            print("MacXT: port \(WebBrowserProtocol.port) is taken")
            exit(1)
        }
        let queue = DispatchQueue(label: "MacXT web host")
        listener.newConnectionHandler = { connection in serve(connection, on: queue) }
        listener.start(queue: queue)
        print("MacXT: serving the web browser on 127.0.0.1:\(WebBrowserProtocol.port)")
        NSApplication.shared.run()
        exit(0)
    }

    private nonisolated static func serve(_ connection: NWConnection, on queue: DispatchQueue) {
        let service = WebBrowserService()
        final class Outstanding: @unchecked Sendable { var count = 0 }
        let outstanding = Outstanding()
        service.opened(send: { data in
            queue.async {
                outstanding.count += 1
                connection.send(content: data, completion: .contentProcessed { _ in
                    outstanding.count -= 1
                    if outstanding.count == 0 { service.drained() }
                })
            }
        }, close: { connection.cancel() })
        connection.start(queue: queue)
        @Sendable func listen() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let data, !data.isEmpty { service.received(data) }
                if complete || error != nil {
                    service.closed()
                    connection.cancel()
                } else {
                    listen()
                }
            }
        }
        listen()
    }
}
