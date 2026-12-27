// Cross-package guest-service conformances and registration belong to Core.
import SharedClipboard
import PostScriptPrinting
import UserModeNetwork

extension GuestClipboard.Link: @retroactive GuestService {}
extension LinePrinterDaemon: @retroactive GuestService {}
extension RawPrinterPort: @retroactive GuestService {}

public extension UserNetwork {
    func attach(_ printer: GuestPrinter) {
        let description = GuestPrinter.announcement
        announce(NetworkPrinter(name: description.name, note: description.note, type: description.type, queue: description.queue))
        addService(port: LinePrinterDaemon.port) { LinePrinterDaemon(printer) }
        addService(port: RawPrinterPort.port) { RawPrinterPort(printer) }
    }

    func attach(_ clipboard: GuestClipboard) {
        addService(port: GuestClipboard.port) { clipboard.service() }
    }
}
