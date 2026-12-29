// Origin credit: Previous NeXT Emulator (r1901, https://sourceforge.net/projects/previous/).
// MacXT's first network (4f9cee8, UserNetwork.swift:23-43) had the plan 10.0.2.0/24 with gateway .2,
// name server .3 and guest .15, and gateway address 52:54:00:12:35:02, as src/slirp/ctl.h:2-22 and
// src/slirp/slirp.c:17-18 and 660 have. MacXT commit 517d8b7 notes the plan is also QEMU's.
// Previous's readme.previous.txt:588 names Andreas Grabher, Simon Schubiger and Gilles Fétis as
// its authors; the code cited names no individual author, so this credit is to the project.
// This records where the code began; it has been rewritten since. Evidence and limits: MacXT's
// Documentation/PREVIOUS_SOURCE_ATTRIBUTION_2026-12-29.md. Notices and references below still apply.
//
// The guest's private network as the machine and the application see it: its plan, and the way
// in and out for frames. What it does with them is Gateway.swift. From CLEANROOM_II.md, sections
// 3 and 4.1.
// Manual: none; the addresses and names are MacXT's own ([compat]).
import Foundation

/// A private 10.7.4.0/24 network behind a NAT that is this Mac, needing no privileges.
///
/// The gateway (10.7.4.1) answers ARP, ping, BOOTP, RIP, NTP, NetInfo and the names
/// "next" and "mac" itself; the guest's other TCP connections and UDP datagrams leave through
/// ordinary host sockets.
///
/// This is only a handle. Everything that happens does so in the `Gateway`, on a serial queue,
/// whose pending work keeps the gateway alive and never this: so the handle can be let go at any
/// time and from any thread, also while frames are on their way.
public final class UserNetwork: @unchecked Sendable {
    // The network's fixed plan.
    static let network: UInt32 = 0x0A07_0400, mask: UInt32 = 0xFFFF_FF00
    static let gateway = network | 1, nameServer = network | 53, guest = network | 20, broadcast = network | 0xFF
    static let gatewayMAC: [UInt8] = [0x02, 0x4D, 0x58, 0x54, 0x00, 0x01]
    static let guestName = "next", gatewayName = "mac"

    let queue: DispatchQueue
    /// Touched on `queue` only.
    let engine: Gateway
    private let line = FrameLine()

    public init(nameServer: String? = nil, gatewayHost: String = "127.0.0.1") {
        queue = DispatchQueue(label: "MacXT network")
        engine = Gateway(queue: queue, line: line, gatewayHost: gatewayHost,
                         hostNameServer: nameServer)
    }

    deinit { queue.async { [engine] in engine.stop() } }

    /// Like pre2, read the first IPv4 resolver for each forwarded DNS request.
    static func systemNameServer() -> String? {
        guard let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) else { return nil }
        return nameServer(in: text)
    }

    static func nameServer(in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard words.count >= 2, words[0] == "nameserver" else { continue }
            let parts = words[1].split(separator: ".", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { UInt8($0) }
            if parts.count == 4, numbers.count == 4 { return numbers.map(String.init).joined(separator: ".") }
        }
        return nil
    }

    public func addService(port: UInt16, _ make: @escaping @Sendable () -> any GuestService) {
        queue.sync { engine.services[port] = make }
    }

    /// Has the guest find a printer. To be called before it starts, for it keeps what it was told.
    public func announce(_ printer: NetworkPrinter) { queue.sync { engine.announce(printer) } }

    /// Has the guest find a folder, which a program for its files (NFS) serves: it is
    /// /Net/mac and `path` there. To be called before the guest starts.
    public func announce(folder path: String) { queue.sync { engine.announce(folder: path) } }

    /// Lets the guest call a program of the application's.
    public func add(_ program: RemoteProgram) { queue.sync { engine.programs.add(program) } }

    public var counts: (sent: Int, received: Int) { line.counts }

    public func transmit(_ frame: [UInt8]) {
        line.countSent()
        queue.async { [engine] in engine.input(frame) }
    }

    public func receive() -> [UInt8]? { line.take() }

    public func whenFramesArrive(_ call: @escaping @Sendable () -> Void) { line.whenFramesArrive(call) }

    /// Returns when every frame transmitted so far has been handled.
    public func settle() { queue.sync {} }

    /// The forwarded ports can be had again when this returns.
    public func stop() {
        queue.sync { engine.stop() }
        _ = engine.openPorts.wait(timeout: .now() + 1)
    }
}
