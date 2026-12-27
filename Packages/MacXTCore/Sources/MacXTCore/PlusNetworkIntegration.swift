// Cross-package guest-service conformances and registration belong to Core.
import SharedClipboard
import UserModeNetwork

extension GuestClipboard.Link: @retroactive GuestService {}

public extension UserNetwork {
    func attach(_ clipboard: GuestClipboard) {
        addService(port: GuestClipboard.port) { clipboard.service() }
    }
}
