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
// From this module's CLEANROOM_SPEC.md, Part 3.
// Manual: Apple's bpf(4) and <net/bpf.h> (the device, its requests, struct bpf_hdr and the
//   filter's instructions), <sys/ioccom.h> (request numbers), getifaddrs(3); IEEE 802.3 for
//   the destination address and its group bit. Nothing here is NeXT's.

import Darwin
import Foundation
import MB8795Ethernet

public final class BPFLink: NetworkAttachment, @unchecked Sendable {
    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let interface: String
    private let descriptor: Int32
    private let lock = NSLock()
    private var waiting: [[UInt8]] = []
    private var head = 0
    private var stopped = false
    private var reader: Thread?
    public private(set) var counts = (sent: 0, received: 0)

    /// sys/ioccom.h: direction, parameter length, group 'B', number.
    private static func request(_ direction: UInt32, _ number: UInt32, _ length: Int) -> UInt {
        UInt(direction | (UInt32(length) & 0x1FFF) << 16 | 0x42 << 8 | number)
    }
    private static let out: UInt32 = 0x4000_0000, into: UInt32 = 0x8000_0000, none: UInt32 = 0x2000_0000

    /// Opens a free /dev/bpf device on `interface` and lets through frames for `address`
    /// (the guest's six-byte Ethernet address) and group frames.
    public init(interface: String, address: [UInt8]) throws {
        guard address.count == 6 else { throw Failure(message: "An Ethernet address is six bytes.") }
        let name = Array(interface.utf8)
        guard !name.isEmpty, name.count < 16 else { throw Failure(message: "No such interface: \(interface)") }
        self.interface = interface
        var fd: Int32 = -1
        var error = ENOENT
        for unit in 0..<256 {
            fd = open("/dev/bpf\(unit)", O_RDWR)
            if fd >= 0 { break }
            error = errno
            if error != EBUSY { break }
        }
        guard fd >= 0 else {
            throw Failure(message: error == EACCES
                ? "No permission for /dev/bpf*. Give your user read and write access (Wireshark's ChmodBPF does), or turn bridging off."
                : "Could not open a BPF device: \(String(cString: strerror(error)))")
        }
        descriptor = fd
        func set(_ request: UInt, _ argument: UnsafeMutableRawPointer, _ what: String) throws {
            guard ioctl(fd, request, argument) >= 0 else {
                let reason = String(cString: strerror(errno))
                close(fd)
                throw Failure(message: "Bridging to \(interface): \(what) failed: \(reason)")
            }
        }
        var request = [UInt8](repeating: 0, count: 32)      // struct ifreq
        request.replaceSubrange(0..<name.count, with: name)
        try request.withUnsafeMutableBytes { try set(Self.request(Self.into, 108, 32), $0.baseAddress!, "attaching") }  // BIOCSETIF
        var one: UInt32 = 1, zero: UInt32 = 0
        try set(Self.request(Self.into, 112, 4), &one, "immediate mode")           // BIOCIMMEDIATE
        try set(Self.request(Self.into, 117, 4), &one, "complete headers")         // BIOCSHDRCMPLT
        try set(Self.request(Self.into, 119, 4), &zero, "hiding own frames")        // BIOCSSEESENT
        var timeout = timeval(tv_sec: 0, tv_usec: 100_000)
        try set(Self.request(Self.into, 109, MemoryLayout<timeval>.size), &timeout, "read timeout") // BIOCSRTIMEOUT
        try Self.filterProgram(for: address).install(on: fd) { reason in
            close(fd)
            return Failure(message: "Bridging to \(interface): filter failed: \(reason)")
        }
        guard ioctl(fd, Self.request(Self.none, 105, 0)) >= 0 else {          // BIOCPROMISC
            let reason = String(cString: strerror(errno))
            close(fd)
            throw Failure(message: "Bridging to \(interface): promiscuous mode failed: \(reason)")
        }
        var length: UInt32 = 0
        try set(Self.request(Self.out, 102, 4), &length, "buffer size")           // BIOCGBLEN
        let size = Int(length)
        let thread = Thread { [self] in readLoop(size: size) }
        thread.name = "MacXT bridge \(interface)"
        reader = thread
        thread.start()
    }

    deinit { stop() }

    // MARK: NetworkAttachment

    public func transmit(_ frame: [UInt8]) {
        let written = frame.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        if written > 0 { lock.withLock { counts.sent += 1 } }
    }

    public func receive() -> [UInt8]? {
        lock.withLock {
            guard head < waiting.count else { return nil }
            let frame = waiting[head]
            head += 1
            counts.received += 1
            if head == waiting.count || head >= 256 {
                waiting.removeFirst(head)
                head = 0
            }
            return frame
        }
    }

    /// Ends reading (within the 0.1 s read timeout) and closes the device.
    public func stop() {
        let reading: Thread? = lock.withLock {
            if stopped { return nil }
            stopped = true
            return reader
        }
        guard reading != nil else { return }
        reader = nil
        // The reader closes the descriptor when it sees `stopped`.
    }

    // MARK: Reading

    /// One read gives several frames, each after a `struct bpf_hdr`: timestamp (8), captured
    /// length (4), original length (4), header length (2); the next header is 4-byte aligned.
    private func readLoop(size: Int) {
        var buffer = [UInt8](repeating: 0, count: max(size, 4096))
        while !lock.withLock({ stopped }) {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else {
                if count < 0, errno != EAGAIN, errno != EINTR { break }
                continue
            }
            var frames: [[UInt8]] = []
            var at = 0
            buffer.withUnsafeBytes { raw in
                while at + 18 <= count {
                    let captured = Int(raw.loadUnaligned(fromByteOffset: at + 8, as: UInt32.self))
                    let header = Int(raw.loadUnaligned(fromByteOffset: at + 16, as: UInt16.self))
                    let start = at + header
                    guard header >= 18, start + captured <= count else { break }
                    frames.append(Array(raw[start..<start + captured]))
                    at = (start + captured + 3) & ~3
                }
            }
            if !frames.isEmpty {
                lock.withLock {
                    // A guest that does not take its frames must not make this grow without end.
                    if waiting.count - head < 512 { waiting += frames }
                }
            }
        }
        close(descriptor)
    }

    // MARK: Filter

    /// Classic BPF: accept a group destination or the guest's own; reject the rest.
    struct Filter {
        let instructions: [(code: UInt16, ifTrue: UInt8, ifFalse: UInt8, k: UInt32)]

        func install(on fd: Int32, failure: (String) -> Failure) throws {
            var bytes = [UInt8]()
            for i in instructions {
                withUnsafeBytes(of: i.code) { bytes += $0 }
                bytes += [i.ifTrue, i.ifFalse]
                withUnsafeBytes(of: i.k) { bytes += $0 }
            }
            try bytes.withUnsafeMutableBytes { code in
                var program = bpf_program(bf_len: UInt32(instructions.count),
                                          bf_insns: code.baseAddress!.assumingMemoryBound(to: bpf_insn.self))
                guard ioctl(fd, BPFLink.request(BPFLink.into, 103, MemoryLayout<bpf_program>.size), &program) >= 0 else {
                    throw failure(String(cString: strerror(errno)))
                }
            }
        }
    }

    static func filterProgram(for address: [UInt8]) -> Filter {
        let high = UInt32(address[0]) << 8 | UInt32(address[1])
        let low = UInt32(address[2]) << 24 | UInt32(address[3]) << 16 | UInt32(address[4]) << 8 | UInt32(address[5])
        return Filter(instructions: [
            (0x30, 0, 0, 0),         // ldb [0]       first destination byte
            (0x45, 4, 0, 1),         // jset #1       group address: accept
            (0x28, 0, 0, 0),         // ldh [0]
            (0x15, 0, 3, high),      // jeq high      else reject
            (0x20, 0, 0, 2),         // ld [2]
            (0x15, 0, 1, low),       // jeq low       else reject
            (0x06, 0, 0, 0xFFFF),    // ret #65535    whole frame
            (0x06, 0, 0, 0),         // ret #0
        ])
    }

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
