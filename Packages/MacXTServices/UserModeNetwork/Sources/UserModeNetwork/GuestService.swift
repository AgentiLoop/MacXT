// What a service inside MacXT, reached by the guest at a gateway TCP port, has to offer.
// From CLEANROOM_II.md, section 3.
// Manual: none; MacXT's own interface.
import Foundation

/// A server living inside the emulator, reached by the guest at a gateway TCP port.
/// All four calls arrive on the network's serial queue.
public protocol GuestService: AnyObject {
    /// The guest connected. `send` queues bytes for the guest; `close` ends the connection
    /// once they have been delivered. Both may be called from any thread.
    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void)
    /// Bytes from the guest, in order.
    func received(_ data: Data)
    /// The guest has acknowledged everything sent so far.
    func drained()
    /// The guest closed the connection, or it is gone.
    func closed()
}
