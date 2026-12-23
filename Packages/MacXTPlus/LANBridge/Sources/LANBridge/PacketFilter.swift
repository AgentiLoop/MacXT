// The Mac's packet filter device: opening one on an interface, what it lets through, and the
// frames in what is read from it. From CLEANROOM_SPEC.md, 3.1, 3.2 and 3.4.
// Manual: Apple's bpf(4) and <net/bpf.h> (the device, its requests, struct bpf_hdr and the
//   filter's instructions), <sys/ioccom.h> (request numbers); IEEE 802.3 for the destination
//   address and its group bit.
import Darwin

/// Classic BPF: accept a group destination or the guest's own; reject the rest.
struct Filter {
    var instructions: [bpf_insn]

    init(for address: [UInt8]) {
        let high = address[0..<2].reduce(0) { $0 << 8 | UInt32($1) }, low = address[2..<6].reduce(0) { $0 << 8 | UInt32($1) }
        instructions = [
            bpf_insn(code: 0x30, jt: 0, jf: 0, k: 0),       // ldb [0]       first destination byte
            bpf_insn(code: 0x45, jt: 4, jf: 0, k: 1),       // jset #1       group address: accept
            bpf_insn(code: 0x28, jt: 0, jf: 0, k: 0),       // ldh [0]
            bpf_insn(code: 0x15, jt: 0, jf: 3, k: high),    // jeq high      else reject
            bpf_insn(code: 0x20, jt: 0, jf: 0, k: 2),       // ld [2]
            bpf_insn(code: 0x15, jt: 0, jf: 1, k: low),     // jeq low       else reject
            bpf_insn(code: 0x06, jt: 0, jf: 0, k: 0xFFFF),  // ret #65535    whole frame
            bpf_insn(code: 0x06, jt: 0, jf: 0, k: 0),       // ret #0
        ]
    }
}

enum PacketFilter {
    /// Room for all the frames that may wait for the guest (`FrameLine`), if the Mac allows it.
    static let readSize: UInt32 = 512 << 10

    /// A device attached to `interface` that passes the frames for `address`, and the size its
    /// reads must have. The descriptor is the caller's to close, and does not block.
    static func open(on interface: String, for address: [UInt8]) throws -> (descriptor: Int32, readSize: Int) {
        let descriptor = try openFree()
        do {
            func request<Argument>(_ number: UInt32, _ direction: UInt32, _ argument: inout Argument, _ what: String) throws {
                // sys/ioccom.h: direction, the argument's length, group 'B', number.
                let code = direction | UInt32(MemoryLayout<Argument>.size & 0x1FFF) << 16 | 0x42 << 8 | number
                try check(withUnsafeMutablePointer(to: &argument) { ioctl(descriptor, UInt(code), $0) }, what)
            }
            func check(_ result: Int32, _ what: String) throws {
                guard result < 0 else { return }
                throw BPFLink.Failure(message: "Bridging to \(interface): \(what) failed: \(String(cString: strerror(errno)))")
            }
            let into: UInt32 = 0x8000_0000, out: UInt32 = 0x4000_0000
            var target = ifreq(), yes: UInt32 = 1, no: UInt32 = 0, size = readSize
            withUnsafeMutableBytes(of: &target.ifr_name) { $0.copyBytes(from: interface.utf8) }
            // The Mac's own choice, 4096 bytes, is full after two long frames. It gives what it can
            // of this, but only before the device is attached.
            try request(102, into | out, &size, "buffer size")      // BIOCSBLEN
            try request(108, into, &target, "attaching")            // BIOCSETIF
            try request(112, into, &yes, "immediate mode")          // BIOCIMMEDIATE
            try request(117, into, &yes, "complete headers")        // BIOCSHDRCMPLT
            try request(119, into, &no, "hiding own frames")        // BIOCSSEESENT
            var filter = Filter(for: address)
            try filter.instructions.withUnsafeMutableBufferPointer { code in
                var program = bpf_program(bf_len: UInt32(code.count), bf_insns: code.baseAddress)
                try request(103, into, &program, "filter")          // BIOCSETF
            }
            try check(ioctl(descriptor, 0x2000_0000 | 0x42 << 8 | 105), "promiscuous mode")     // BIOCPROMISC
            try request(102, out, &size, "buffer size")             // BIOCGBLEN
            try check(fcntl(descriptor, F_SETFL, O_NONBLOCK), "reading without waiting")
            return (descriptor, max(Int(size), 4096))
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func openFree() throws -> Int32 {
        var error = ENOENT
        for unit in 0..<256 {
            let descriptor = Darwin.open("/dev/bpf\(unit)", O_RDWR | O_CLOEXEC)
            if descriptor >= 0 { return descriptor }
            error = errno
            if error != EBUSY { break }
        }
        throw BPFLink.Failure(message: error == EACCES
            ? "No permission for /dev/bpf*. Give your user read and write access (Wireshark's ChmodBPF does), or turn bridging off."
            : "Could not open a BPF device: \(String(cString: strerror(error)))")
    }

    /// One read gives several frames, each after a `struct bpf_hdr`: timestamp (8), captured
    /// length (4), original length (4), header length (2); the next header is 4-byte aligned.
    static func forEachFrame(in bytes: UnsafeRawBufferPointer, _ body: ([UInt8]) -> Void) {
        var at = 0
        while at + 18 <= bytes.count {
            let captured = Int(bytes.loadUnaligned(fromByteOffset: at + 8, as: UInt32.self))
            let header = Int(bytes.loadUnaligned(fromByteOffset: at + 16, as: UInt16.self))
            let start = at + header, end = start + captured
            guard header >= 18, end <= bytes.count else { return }
            body([UInt8](bytes[start..<end]))
            at = (end + 3) & ~3
        }
    }
}
