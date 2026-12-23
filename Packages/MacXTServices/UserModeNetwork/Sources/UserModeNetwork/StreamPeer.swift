// The other end of a guest TCP connection: a socket of the Mac's, a service inside MacXT, or the NetInfo server.
// From CLEANROOM_II.md, section 4.13.
// Manual: none named; the TCP the gateway speaks to the guest is specified in 4.13.
import Foundation
import Network

// MARK: - The other end of a guest connection

/// Whatever a guest TCP connection is joined to: a host socket or an in-process service.
/// Every callback arrives on the network's queue.
protocol StreamPeer: AnyObject {
    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void)
    /// Sends bytes on; `final` ends the stream after them. `done` reports success.
    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void)
    /// The next bytes for the guest, whether the stream has ended, and whether it failed.
    func read(_ done: @escaping @Sendable (_ data: Data?, _ complete: Bool, _ failed: Bool) -> Void)
    func drained()
    func close()
}

/// A real TCP connection made from the host on the guest's behalf.
final class SocketPeer: StreamPeer, @unchecked Sendable {
    let connection: NWConnection

    /// One that somebody on the Mac has made to us.
    init(_ connection: NWConnection) { self.connection = connection }

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 30
        connection = NWConnection(host: host, port: port, using: NWParameters(tls: nil, tcp: tcp))
    }

    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready(true)
            case .failed, .waiting: ready(false)      // a refused connection waits
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
        connection.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: final,
                        completion: .contentProcessed { done($0 == nil) })
    }

    func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            done(data, complete, error != nil)
        }
    }

    func drained() {}

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// A `GuestService` living in this process, behind a gateway port.
final class ServicePeer: StreamPeer, @unchecked Sendable {
    let service: any GuestService
    var queue: DispatchQueue?
    var outgoing = Data()
    var ended = false            // the service has said all it will say
    var shut = false             // the service has been told the connection is over
    var pendingRead: (@Sendable (Data?, Bool, Bool) -> Void)?

    init(_ service: any GuestService) { self.service = service }

    func open(on queue: DispatchQueue, _ ready: @escaping @Sendable (Bool) -> Void) {
        self.queue = queue
        let me = Unretained(self)
        service.opened(send: { data in queue.async { me.peer?.deliver(data, last: false) } },
                       close: { queue.async { me.peer?.deliver(nil, last: true) } })
        queue.async { ready(true) }
    }

    /// Lets the service's callbacks outlive the connection without keeping it alive.
    struct Unretained: @unchecked Sendable {
        weak var peer: ServicePeer?
        init(_ peer: ServicePeer) { self.peer = peer }
    }

    func deliver(_ data: Data?, last: Bool) {
        guard !shut, !ended else { return }
        if let data { outgoing.append(data) }
        ended = last
        if pendingRead != nil, !outgoing.isEmpty || ended { handOver() }
    }

    func handOver() {
        guard let reader = pendingRead else { return }
        let data = outgoing
        pendingRead = nil
        outgoing = Data()
        reader(data, ended, false)
    }

    func write(_ data: Data?, final: Bool, _ done: @escaping @Sendable (Bool) -> Void) {
        if let data, !data.isEmpty { service.received(data) }
        if final {
            shut = true
            service.closed()
            ended = true
            if let reader = pendingRead {
                pendingRead = nil
                reader(nil, true, false)
            }
        }
        queue?.async { done(true) }
    }

    func read(_ done: @escaping @Sendable (Data?, Bool, Bool) -> Void) {
        pendingRead = done
        if !outgoing.isEmpty || ended { handOver() }
    }

    func drained() {
        if !shut { service.drained() }
    }

    func close() {
        pendingRead = nil
        guard !shut else { return }
        shut = true
        service.closed()
    }
}
