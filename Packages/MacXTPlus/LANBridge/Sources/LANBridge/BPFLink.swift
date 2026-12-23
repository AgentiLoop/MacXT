// The guest's Ethernet put straight onto one of the Mac's network interfaces through the
// Berkeley Packet Filter (/dev/bpf*, bpf(4)). The guest's frames leave the Mac unchanged
// and frames for the guest's own address come back: the guest is a machine of its own on
// the LAN, gets its address from the LAN's BOOTP/DHCP server and can be reached from it.
// Nothing is translated, so the gateway's services (WebBrowser, System Info, printing)
// are not there while bridged.
//
// The interface is put in promiscuous mode, which is what brings frames addressed to the
// guest's address to this process; a kernel filter passes only those and group (broadcast,
// multicast) frames. /dev/bpf* belongs to root: the user running MacXT needs read and write
// access to it (Wireshark's ChmodBPF arranges that), or this fails with a message saying so.
// Wi-Fi access points normally drop frames from an address that has not joined them, so a
// wired (or Thunderbolt/USB Ethernet) interface is the one to bridge.
//
// From this module's CLEANROOM_SPEC.md, Part 3. The device itself is PacketFilter.swift.
// Manual: getifaddrs(3); PacketFilter.swift names those for the device. Nothing here is NeXT's.

import Darwin
import Foundation
import MB8795Ethernet
import os

/// The guest's wire, joined to one of the Mac's.
///
/// The descriptor belongs to whoever may use it: `descriptor` has it as long as frames may be
/// sent, and the source closes it when it has read for the last time. So no frame can go to a
/// descriptor that is closed, whose number may by then be another file's.
public final class BPFLink: NetworkAttachment, Sendable {
    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let interface: String
    private let line = FrameLine()
    /// Nil once the link is stopped. Held while a frame is written.
    private let descriptor: OSAllocatedUnfairLock<Int32?>
    private let source: any DispatchSourceRead

    /// Frames the interface took, and frames the guest did.
    public var counts: (sent: Int, received: Int) { line.counts }

    /// Opens a free /dev/bpf device on `interface` and lets through frames for `address`
    /// (the guest's six-byte Ethernet address) and group frames.
    public convenience init(interface: String, address: [UInt8]) throws {
        guard address.count == 6 else { throw Failure(message: "An Ethernet address is six bytes.") }
        guard (1..<Int(IFNAMSIZ)).contains(interface.utf8.count) else { throw Failure(message: "No such interface: \(interface)") }
        let device = try PacketFilter.open(on: interface, for: address)
        self.init(interface: interface, descriptor: device.descriptor, readSize: device.readSize)
    }

    /// Takes over `number`, which must not block and gives what a packet filter device gives.
    init(interface: String, descriptor number: Int32, readSize: Int) {
        self.interface = interface
        descriptor = .init(initialState: number)
        source = DispatchSource.makeReadSource(fileDescriptor: number, queue: DispatchQueue(label: "MacXT bridge \(interface)", qos: .userInitiated))
        // Neither handler holds the link: it goes when its owner lets go of it.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: readSize, alignment: 8)
        source.setEventHandler { [line, weak self] in
            let count = read(number, buffer.baseAddress, buffer.count)
            if count > 0 {
                PacketFilter.forEachFrame(in: UnsafeRawBufferPointer(rebasing: buffer[..<count])) { line.append($0) }
            } else if count < 0, errno != EAGAIN, errno != EINTR {
                self?.stop()        // nothing more will come
            }
        }
        source.setCancelHandler {
            close(number)
            buffer.deallocate()
        }
        source.activate()
    }

    deinit { stop() }

    // MARK: NetworkAttachment

    /// Lost if the interface does not take it, or the link is stopped.
    public func transmit(_ frame: [UInt8]) {
        descriptor.withLock { descriptor in
            if let descriptor, write(descriptor, frame, frame.count) > 0 { line.countSent() }
        }
    }

    public func receive() -> [UInt8]? { line.take() }

    public func whenFramesArrive(_ call: @escaping @Sendable () -> Void) { line.whenFramesArrive(call) }

    /// Ends reading and closes the device. Nothing is written once this has returned.
    public func stop() {
        descriptor.withLock { $0 = nil }
        source.cancel()
    }

    // MARK: The Mac's interfaces

    /// Ethernet interfaces of this Mac that are up, by name (en0, en1, ...).
    public static func interfaces() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var names: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let type = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee.sdl_type }
            guard type == UInt8(IFT_ETHER) else { continue }
            let name = String(cString: item.ifa_name)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }
}
