import Foundation

// MARK: - XDR (RFC 1014)

/// Builds an XDR byte stream (calls chain): everything is a sequence of big-endian 32-bit units.
private final class XDRWriter {
    private(set) var bytes: [UInt8] = []

    @discardableResult
    func long(_ value: UInt32) -> Self {
        withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        return self
    }

    @discardableResult
    func long(_ value: Int) -> Self { long(UInt32(truncatingIfNeeded: value)) }

    @discardableResult
    func opaque<C: Collection>(_ data: C) -> Self where C.Element == UInt8 {
        let count = data.count
        long(count)
        bytes.append(contentsOf: data)
        bytes.append(contentsOf: repeatElement(0, count: (4 - count % 4) % 4))
        return self
    }

    @discardableResult
    func string(_ text: String) -> Self { opaque(text.utf8) }

    @discardableResult
    func strings(_ list: [String]) -> Self {
        long(list.count)
        list.forEach { string($0) }
        return self
    }

    @discardableResult
    func raw(_ data: [UInt8]) -> Self {
        bytes += data
        return self
    }
}

/// Takes an XDR byte stream apart; every read fails (nil) rather than run off the end.
private struct XDRReader {
    let bytes: ArraySlice<UInt8>
    var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    var rest: ArraySlice<UInt8> { bytes[position...] }

    mutating func long() -> UInt32? {
        guard bytes.endIndex - position >= 4 else { return nil }
        defer { position += 4 }
        return bytes[position..<position + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func opaque() -> ArraySlice<UInt8>? {
        guard let length = long().map(Int.init), length <= 4096, bytes.endIndex - position >= length else { return nil }
        let data = bytes[position..<position + length]
        position = min(bytes.endIndex, position + ((length + 3) & ~3))
        return data
    }

    mutating func string() -> String? { opaque().map { String(decoding: $0, as: UTF8.self) } }
}

// MARK: - The server

/// The read-only NetInfo "network" domain of the user-mode network, served over Sun RPC
/// together with the port mapper, bootparams WHOAMI and the NetInfo binder — what a
/// NeXTSTEP machine asks for when it starts up on a network.
struct NetInfoServer {
    static let portMapperPort: UInt16 = 111, bindingPort: UInt16 = 986, netInfoPort: UInt16 = 987
    static let ports: Set<UInt16> = [portMapperPort, bindingPort, netInfoPort]

    private enum Program: UInt32 {
        case portMapper = 100_000
        case bootParams = 100_026
        case netInfo = 200_100_000
        case binder = 200_100_001

        var port: UInt16? {
            switch self {
            case .portMapper, .bootParams: NetInfoServer.portMapperPort
            case .binder: NetInfoServer.bindingPort
            case .netInfo: nil
            }
        }
    }

    /// What a procedure came to; each maps to an RPC accept status.
    private enum Outcome {
        case result([UInt8])        // 0 SUCCESS
        case unavailable            // 1 PROG_UNAVAIL
        case noSuchProcedure        // 3 PROC_UNAVAIL
        case garbage                // 4 GARBAGE_ARGS
    }

    /// NetInfo status codes used here.
    private enum Status: Int { case ok = 0, badID = 1, noDirectory = 5, noProperty = 6, networkRoot = 11 }

    struct Directory {
        var parent: Int?
        var children: [Int] = []
        var properties: [(key: String, values: [String])]

        func values(_ key: String) -> [String]? { properties.first { $0.key == key }?.values }
    }

    let directories: [Directory]
    private let machine: String
    private let gateway: UInt32

    init(machine: String, address: UInt32, gatewayName: String, gateway: UInt32, nameServer: UInt32) {
        func dotted(_ a: UInt32, octets: Int = 4) -> String {
            (0..<octets).map { String(a >> (24 - 8 * $0) & 0xFF) }.joined(separator: ".")
        }
        self.machine = machine
        self.gateway = gateway
        // (parent, properties) in ID order; children follow from the parents.
        let layout: [(Int?, [(String, [String])])] = [
            (nil, [("master", ["\(gatewayName)/network"]), ("trusted_networks", [dotted(address, octets: 3)])]),
            (0, [("name", ["machines"])]),
            (1, [("name", [gatewayName]), ("ip_address", [dotted(gateway)]), ("serves", ["./network"])]),
            (1, [("name", [machine]), ("ip_address", [dotted(address)]), ("serves", ["\(machine)/local"])]),
            (1, [("name", ["dns"]), ("ip_address", [dotted(nameServer)])]),
            (0, [("name", ["mounts"])]),
            (0, [("name", ["locations"])]),
            (6, [("name", ["resolver"]), ("nameserver", [dotted(nameServer)])]),
            (6, [("name", ["ntp"]), ("server", [gatewayName]), ("host", [gatewayName])]),
        ]
        directories = layout.indices.map { id in
            Directory(parent: layout[id].0,
                      children: layout.indices.filter { layout[$0].0 == id },
                      properties: layout[id].1.map { (key: $0.0, values: $0.1) })
        }
    }

    // MARK: RPC

    /// The reply to one RPC call message, or nil when the call deserves silence.
    func reply(to call: [UInt8]) -> [UInt8]? { reply(to: call[...]) }

    private func reply(to call: ArraySlice<UInt8>) -> [UInt8]? {
        var message = XDRReader(call)
        guard let xid = message.long(), message.long() == 0, message.long() == 2,
              let programNumber = message.long(), message.long() != nil, let procedure = message.long(),
              message.long() != nil, message.opaque() != nil,      // credentials
              message.long() != nil, message.opaque() != nil       // verifier
        else { return nil }
        let header = XDRWriter()
        header.long(xid).long(1).long(0).long(0).long(0)           // reply, accepted, null verifier

        if programNumber == Program.portMapper.rawValue && procedure == 5 {   // CALLIT
            var forward = XDRReader(message.rest)
            guard let target = forward.long(), forward.long() != nil, let inner = forward.long(),
                  let arguments = forward.opaque(),
                  case .result(let result) = perform(target, inner, arguments) else { return nil }
            let port = Program(rawValue: target)?.port ?? 0
            return header.long(0).long(Int(port)).opaque(result).bytes
        }
        switch perform(programNumber, procedure, message.rest) {
        case .result(let result): return header.long(0).raw(result).bytes
        case .unavailable: return header.long(1).bytes
        case .noSuchProcedure: return header.long(3).bytes
        case .garbage: return header.long(4).bytes
        }
    }

    private func perform(_ programNumber: UInt32, _ procedure: UInt32, _ arguments: ArraySlice<UInt8>) -> Outcome {
        guard let program = Program(rawValue: programNumber) else { return .unavailable }
        var input = XDRReader(arguments)
        let out = XDRWriter()
        switch (program, procedure) {
        case (.portMapper, 0), (.binder, 0), (.netInfo, 0):
            return .result([])
        case (.portMapper, 3):                                          // GETPORT
            guard let asked = input.long() else { return .garbage }
            return .result(out.long(Int(Program(rawValue: asked)?.port ?? 0)).bytes)
        case (.bootParams, 1):                                          // WHOAMI
            out.string(machine).string("").long(1)
            for shift in stride(from: 24, through: 0, by: -8) { out.long(gateway >> UInt32(shift) & 0xFF) }
            return .result(out.bytes)
        case (.binder, 3):                                              // GETREGISTER
            guard let tag = input.string() else { return .garbage }
            return .result(tag == "network" ? out.long(0).long(987).long(987).bytes : out.long(19).bytes)
        case (.binder, 4):                                              // LISTREG
            return .result(out.long(0).long(1).string("network").long(987).long(987).long(0).bytes)
        case (.binder, 8):                                              // BIND
            guard input.long() != nil, input.string() != nil, let tag = input.string() else { return .garbage }
            return tag == "network" ? .result(out.long(0).bytes) : .unavailable
        case (.netInfo, _):
            return netInfo(procedure, &input)
        default:
            return .noSuchProcedure
        }
    }

    // MARK: NetInfo procedures

    private func netInfo(_ procedure: UInt32, _ input: inout XDRReader) -> Outcome {
        let out = XDRWriter()
        func status(_ s: Status) -> Outcome { .result(XDRWriter().long(s.rawValue).bytes) }
        func identify(_ id: Int) { out.long(id).long(1) }
        func properties(of id: Int) {
            out.long(directories[id].properties.count)
            for property in directories[id].properties { out.string(property.key).strings(property.values) }
        }

        switch procedure {
        case 1:                                                         // STATISTICS
            let checksum = directories.indices.reduce(0) { $0 + $1 + 1 }
            return .result(out.long(1).string("checksum").strings([String(checksum)]).bytes)
        case 2:                                                         // ROOT
            out.long(Status.ok.rawValue); identify(0)
            return .result(out.bytes)
        case 22:                                                        // RPARENT
            return status(.networkRoot)
        default:
            break
        }

        guard let number = input.long(), input.long() != nil else { return .garbage }
        guard number < directories.count else { return status(.badID) }
        let id = Int(number), directory = directories[id]
        let withValue = { (key: String, value: String) in
            directory.children.filter { directories[$0].values(key)?.contains(value) == true }
        }
        out.long(Status.ok.rawValue)

        switch procedure {
        case 3:                                                         // SELF
            identify(id)
        case 4:                                                         // PARENT
            guard let parent = directory.parent else { return status(.networkRoot) }
            out.long(parent); identify(id)
        case 7:                                                         // READ
            identify(id); properties(of: id)
        case 9:                                                         // CHILDREN
            out.long(directory.children.count)
            directory.children.forEach { out.long($0) }
            identify(id)
        case 10:                                                        // LOOKUP
            guard let key = input.string(), let value = input.string() else { return .garbage }
            let found = withValue(key, value)
            guard !found.isEmpty else { return status(.noDirectory) }
            out.long(found.count)
            found.forEach { out.long($0) }
            identify(id)
        case 11:                                                        // LIST
            guard let key = input.string() else { return .garbage }
            out.long(directory.children.count)
            for child in directory.children {
                out.long(child)
                if let values = directories[child].values(key) { out.long(1).strings(values) } else { out.long(0) }
            }
            identify(id)
        case 14:                                                        // READPROP
            guard let index = input.long() else { return .garbage }
            guard index < directory.properties.count else { return status(.noProperty) }
            out.strings(directory.properties[Int(index)].values)
            identify(id)
        case 17:                                                        // LISTPROPS
            out.strings(directory.properties.map(\.key))
            identify(id)
        case 28:                                                        // LOOKUPREAD
            guard let key = input.string(), let value = input.string() else { return .garbage }
            guard let child = withValue(key, value).first else { return status(.noDirectory) }
            identify(child); properties(of: child)
        default:
            return .noSuchProcedure
        }
        return .result(out.bytes)
    }

    // MARK: Record marking (RFC 1057 §10)

    /// Answers every complete record at the front of `buffer` and removes it; a partial
    /// record is left for later, and a record not marked last (or too long) ends the input.
    func replies(in buffer: inout [UInt8]) -> [UInt8] {
        let output = XDRWriter()
        var used = 0
        while buffer.count - used >= 4 {
            let word = UserNetwork.long(buffer[used...], 0)
            let length = Int(word & 0x7FFF_FFFF)
            guard word & 0x8000_0000 != 0, length <= 65_536 else {
                used = buffer.count
                break
            }
            guard buffer.count - used - 4 >= length else { break }
            if let answer = reply(to: buffer[used + 4..<used + 4 + length]) {
                output.long(UInt32(answer.count) | 0x8000_0000).raw(answer)
            }
            used += 4 + length
        }
        buffer.removeFirst(used)
        return output.bytes
    }
}
