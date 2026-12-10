import Foundation

/// The network administration that NeXTSTEP looks for when it starts on a network: a
/// NetInfo domain "network" above the machine's own "local" one, with the remote
/// procedure calls that find and read it. Without such a parent NeXTSTEP waits at
/// startup ("Still searching for parent network administration (NetInfo) server").
///
/// The domain is read-only and holds what a machine alone on this network needs: its own
/// name and address, the gateway's, and the name server to use, which NeXTSTEP's lookup
/// service takes from /locations/resolver. It is served by three programs: the port
/// mapper (100000: GETPORT, and CALLIT for the two broadcasts NeXTSTEP makes, the boot
/// parameter program's WHOAMI and the binding program's BIND), the NetInfo binding
/// program (200100001) and NetInfo itself (200100000, the procedures that read).
/// The calls are Sun RPC with XDR. The procedures are those NeXTSTEP 3.3 was seen to
/// call while starting up and looking up names; not verified against NeXT's
/// documentation of the protocol. What NeXTSTEP's own client asks for is the evidence here:
/// the domain's directories, the checksum it accepts for STATISTICS and the form of each
/// reply. The framing itself is Sun RPC with XDR (RFC 1057, RFC 1014).
struct NetInfoServer {
    /// The ports of the three programs, for UDP and TCP alike.
    static let portMapperPort: UInt16 = 111, bindingPort: UInt16 = 986, netInfoPort: UInt16 = 987
    static let ports: Set<UInt16> = [portMapperPort, bindingPort, netInfoPort]

    private static let portMapper: UInt32 = 100_000, bootParameters: UInt32 = 100_026
    private static let binding: UInt32 = 200_100_001, netInfo: UInt32 = 200_100_000

    /// A directory of the domain: its properties, each a key with values, in order.
    struct Directory {
        var parent: Int?
        var children: [Int] = []
        var properties: [(key: String, values: [String])]
    }

    /// The domain's directories; a directory's ID is its index, and the root is 0.
    private(set) var directories: [Directory]
    private let machineName: String
    private let router: UInt32

    private static func dotted(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String(address >> $0 & 0xFF) }.joined(separator: ".")
    }

    /// A fixed, read-only network domain. Names, record order, the /24 trust prefix
    /// and resolver/NTP entries are guest configuration policy, not RPC requirements.
    init(machine: String, address: UInt32, gatewayName: String, gateway: UInt32, nameServer: UInt32) {
        machineName = machine
        router = gateway
        let hostAddress = Self.dotted(address), dnsAddress = Self.dotted(nameServer)
        directories = [
            Directory(properties: [("master", ["\(gatewayName)/network"]),
                                   ("trusted_networks", [hostAddress.split(separator: ".").dropLast().joined(separator: ".")])]),
            Directory(parent: 0, properties: [("name", ["machines"])]),
            Directory(parent: 1, properties: [("name", [gatewayName]), ("ip_address", [Self.dotted(gateway)]), ("serves", ["./network"])]),
            Directory(parent: 1, properties: [("name", [machine]), ("ip_address", [hostAddress]), ("serves", ["\(machine)/local"])]),
            Directory(parent: 1, properties: [("name", ["dns"]), ("ip_address", [dnsAddress])]),
            Directory(parent: 0, properties: [("name", ["mounts"])]),
            Directory(parent: 0, properties: [("name", ["locations"])]),
            Directory(parent: 6, properties: [("name", ["resolver"]), ("nameserver", [dnsAddress])]),
            Directory(parent: 6, properties: [("name", ["ntp"]), ("server", [gatewayName]), ("host", [gatewayName])])
        ]
        for index in directories.indices {
            if let parent = directories[index].parent { directories[parent].children.append(index) }
        }
    }

    // MARK: XDR

    private struct Reader {
        let data: [UInt8]
        var offset = 0
        mutating func long() -> UInt32? {
            guard offset + 4 <= data.count else { return nil }
            defer { offset += 4 }
            return data[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        mutating func opaque() -> [UInt8]? {
            guard let length = long().map(Int.init), length <= 4096, offset + length <= data.count else { return nil }
            defer { offset += (length + 3) & ~3 }
            return Array(data[offset..<offset + length])
        }
        mutating func string() -> String? { opaque().map { String(decoding: $0, as: UTF8.self) } }
    }

    private static func long(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    private static func long(_ value: Int) -> [UInt8] { long(UInt32(value)) }
    private static func opaque(_ bytes: [UInt8]) -> [UInt8] {
        long(bytes.count) + bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4)
    }
    private static func string(_ text: String) -> [UInt8] { opaque(Array(text.utf8)) }
    private static func names(_ values: [String]) -> [UInt8] { long(values.count) + values.flatMap(string) }
    private static func properties(_ list: [(key: String, values: [String])]) -> [UInt8] {
        long(list.count) + list.flatMap { string($0.key) + names($0.values) }
    }
    // A directory's ID: its number and its instance, which never changes here.
    private static func identifier(_ index: Int) -> [UInt8] { long(index) + long(1) }

    // MARK: Calls

    /// The reply to the remote procedure call `call`, or nil when it gets none: it is
    /// not a call, or a broadcast for a program that is not here.
    func reply(to call: [UInt8]) -> [UInt8]? {
        var reader = Reader(data: call)
        guard let transaction = reader.long(), reader.long() == 0, reader.long() == 2,
              let program = reader.long(), let version = reader.long(), let procedure = reader.long(),
              reader.long() != nil, reader.opaque() != nil, reader.long() != nil, reader.opaque() != nil else { return nil }
        // Accepted, with no verifier; then how it went and the result.
        let accepted = Self.long(transaction) + Self.long(1) + Self.long(0) + Self.long(0) + Self.long(0)
        let arguments = Array(call[reader.offset...])
        if program == Self.portMapper, procedure == 5 {
            // An indirect call: answered only when the program called has an answer.
            var inner = Reader(data: arguments)
            guard let program = inner.long(), let version = inner.long(), let procedure = inner.long(),
                  let arguments = inner.opaque(),
                  case .result(let result)? = perform(program, version, procedure, arguments) else { return nil }
            return accepted + Self.long(0) + Self.long(Int(port(of: program))) + Self.opaque(result)
        }
        switch perform(program, version, procedure, arguments) {
        case .result(let result)?: return accepted + Self.long(0) + result
        case .noProcedure?: return accepted + Self.long(3)
        case .garbage?: return accepted + Self.long(4)
        case nil: return accepted + Self.long(1) // no such program
        }
    }

    private enum Outcome { case result([UInt8]), noProcedure, garbage }

    private func port(of program: UInt32) -> UInt16 {
        switch program {
        case Self.portMapper, Self.bootParameters: Self.portMapperPort
        case Self.binding: Self.bindingPort
        default: 0
        }
    }

    private func perform(_ program: UInt32, _ version: UInt32, _ procedure: UInt32, _ arguments: [UInt8]) -> Outcome? {
        var reader = Reader(data: arguments)
        switch (program, procedure) {
        case (Self.portMapper, 0), (Self.binding, 0), (Self.netInfo, 0): return .result([])
        case (Self.portMapper, 3): // GETPORT: program, version, protocol, port
            guard let program = reader.long() else { return .garbage }
            return .result(Self.long(Int(port(of: program))))
        case (Self.portMapper, _): return .noProcedure
        case (Self.bootParameters, 1): // WHOAMI: the name, no domain, the router's address
            return .result(Self.string(machineName) + Self.string("") + Self.long(1)
                           + [24, 16, 8, 0].flatMap { Self.long(router >> $0 & 0xFF) })
        case (Self.bootParameters, _): return .noProcedure
        case (Self.binding, 3): // GETREGISTER: the ports of the domain with this tag
            guard let tag = reader.string() else { return .garbage }
            return .result(tag == "network" ? Self.long(0) + Self.long(Int(Self.netInfoPort)) + Self.long(Int(Self.netInfoPort))
                           : Self.long(19)) // no such tag
        case (Self.binding, 4): // LISTREG
            return .result(Self.long(0) + Self.long(1) + Self.string("network") + Self.long(Int(Self.netInfoPort))
                           + Self.long(Int(Self.netInfoPort)) + Self.long(0))
        case (Self.binding, 8): // BIND: a child domain asks whether its parent is here
            guard reader.long() != nil, reader.string() != nil, let tag = reader.string() else { return .garbage }
            return tag == "network" ? .result(Self.long(0)) : nil
        case (Self.binding, _): return .noProcedure
        case (Self.netInfo, _): return netInfo(procedure, &reader)
        default: return nil
        }
    }

    private static let ok = long(0), badID = long(1), noDirectory = long(5), noProperty = long(6), networkRoot = long(11)

    private func netInfo(_ procedure: UInt32, _ reader: inout Reader) -> Outcome {
        switch procedure {
        case 1: // STATISTICS: a checksum that tells clones whether they are up to date
            var sum: UInt32 = 0
            for directory in directories {
                for property in directory.properties {
                    sum &+= property.key.utf8.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
                    for value in property.values {
                        sum &+= value.utf8.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
                    }
                }
            }
            return .result(Self.properties([("checksum", [String(sum)])]))
        case 2: return .result(Self.ok + Self.identifier(0)) // ROOT
        case 22: return .result(Self.networkRoot) // RPARENT: this domain has no parent
        default: break
        }
        // The others start with a directory's ID.
        guard let index = reader.long().map(Int.init), reader.long() != nil else { return .garbage }
        guard directories.indices.contains(index) else { return .result(Self.badID) }
        let directory = directories[index]
        func matching(_ key: String, _ value: String) -> [Int] {
            directory.children.filter { child in
                directories[child].properties.contains { $0.key == key && $0.values.contains(value) }
            }
        }
        switch procedure {
        case 3: return .result(Self.ok + Self.identifier(index)) // SELF
        case 4: // PARENT
            guard let parent = directory.parent else { return .result(Self.networkRoot) }
            return .result(Self.ok + Self.long(parent) + Self.identifier(index))
        case 7: return .result(Self.ok + Self.identifier(index) + Self.properties(directory.properties)) // READ
        case 9: // CHILDREN
            return .result(Self.ok + Self.long(directory.children.count) + directory.children.flatMap { Self.long($0) }
                           + Self.identifier(index))
        case 10: // LOOKUP: the children that have this value for this key
            guard let key = reader.string(), let value = reader.string() else { return .garbage }
            let found = matching(key, value)
            guard !found.isEmpty else { return .result(Self.noDirectory) }
            return .result(Self.ok + Self.long(found.count) + found.flatMap { Self.long($0) } + Self.identifier(index))
        case 11: // LIST: each child with its values for one key
            guard let key = reader.string() else { return .garbage }
            var result = Self.ok + Self.long(directory.children.count)
            for child in directory.children {
                result += Self.long(child)
                if let values = directories[child].properties.first(where: { $0.key == key })?.values {
                    result += Self.long(1) + Self.names(values)
                } else {
                    result += Self.long(0)
                }
            }
            return .result(result + Self.identifier(index))
        case 14: // READPROP: the values of the property with this number
            guard let number = reader.long().map(Int.init) else { return .garbage }
            guard directory.properties.indices.contains(number) else { return .result(Self.noProperty) }
            return .result(Self.ok + Self.names(directory.properties[number].values) + Self.identifier(index))
        case 17: // LISTPROPS
            return .result(Self.ok + Self.names(directory.properties.map(\.key)) + Self.identifier(index))
        case 28: // LOOKUPREAD: the first such child's ID and properties
            guard let key = reader.string(), let value = reader.string() else { return .garbage }
            guard let found = directory.children.first(where: { child in
                directories[child].properties.contains { $0.key == key && $0.values.contains(value) }
            }) else { return .result(Self.noDirectory) }
            return .result(Self.ok + Self.identifier(found) + Self.properties(directories[found].properties))
        default: return .noProcedure // everything that would change the domain
        }
    }

    // MARK: Over TCP

    /// Takes the bytes of a connection and returns the replies to the calls that are
    /// complete in `buffer`, each call and reply a record with its four-byte mark.
    func replies(in buffer: inout [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        var offset = 0
        while buffer.count - offset >= 4 {
            let mark = buffer[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let length = Int(mark & 0x7FFF_FFFF)
            // Calls in several fragments, or absurdly long, are not expected here.
            guard mark & 0x8000_0000 != 0, length <= 65_536 else { offset = buffer.count; break }
            guard buffer.count - offset >= 4 + length else { break }
            if let reply = reply(to: Array(buffer[offset + 4..<offset + 4 + length])) {
                output.append(contentsOf: Self.long(UInt32(reply.count) | 0x8000_0000))
                output.append(contentsOf: reply)
            }
            offset += 4 + length
        }
        if offset > 0 { buffer.removeFirst(offset) }
        return output
    }
}
