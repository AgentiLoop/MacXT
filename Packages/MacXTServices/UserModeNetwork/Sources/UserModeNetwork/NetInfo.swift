// The fixed, read-only NetInfo domain the guest looks its network up in, over Sun RPC.
// From CLEANROOM_II.md, section 4.12.
// Manual: RFC 1057 (Sun RPC and its record marking). NetInfo's own procedures are in no
//   manual the project holds; they are specified in 4.12 ([compat]).
import Foundation

/// A printer of the gateway's that the guest is to find by itself.
public struct NetworkPrinter: Equatable, Sendable {
    /// What NeXTSTEP calls it, and a word about it for its print panel.
    public let name: String, note: String
    /// The kind of printer, by the NickName of one of NeXTSTEP's printer descriptions.
    public let type: String
    /// The line printer daemon's name for it.
    public let queue: String

    public init(name: String, note: String, type: String, queue: String) {
        (self.name, self.note, self.type, self.queue) = (name, note, type, queue)
    }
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

    init(machine: String, address: UInt32, gatewayName: String, gateway: UInt32, nameServer: UInt32, printer: NetworkPrinter? = nil, folder: String? = nil) {
        func dotted(_ a: UInt32, octets: Int = 4) -> String {
            (0..<octets).map { String(a >> (24 - 8 * $0) & 0xFF) }.joined(separator: ".")
        }
        self.machine = machine
        self.gateway = gateway
        // (parent, properties) in ID order; children follow from the parents. The directories are
        // the ones NeXTSTEP's lookups were seen to ask this domain for and NeXT's netinfo(5) and
        // ntpd describe (CLEANROOM_SPEC.md, "NetInfo domain: evidence"), by name at each level;
        // of the two machines, the guest comes before the gateway that serves it.
        var layout: [(Int?, [(String, [String])])] = [
            (nil, [("master", ["\(gatewayName)/network"]), ("trusted_networks", [dotted(address, octets: 3)])]),
            (0, [("name", ["locations"])]),
            (1, [("name", ["ntp"]), ("server", [gatewayName]), ("host", [gatewayName])]),
            (1, [("name", ["resolver"]), ("nameserver", [dotted(nameServer)])]),
            (0, [("name", ["machines"])]),
            (4, [("name", [machine]), ("ip_address", [dotted(address)]), ("serves", ["\(machine)/local"])]),
            (4, [("name", [gatewayName]), ("ip_address", [dotted(gateway)]), ("serves", ["./network"])]),
            (0, [("name", ["mounts"])]),
        ]
        if let printer {
            // As NeXTSTEP's PrintManager writes a printer of another machine's: who has it, by which
            // name there, where jobs wait and what kind it is. "mx" 0: of any size.
            layout.append((0, [("name", ["printers"])]))
            layout.append((layout.count - 1, [
                ("name", [printer.name]), ("note", [printer.note]), ("ty", [printer.type]), ("lp", [""]),
                ("rm", [gatewayName]), ("rp", [printer.queue]), ("sd", ["/usr/spool/NeXT/\(printer.name)"]), ("mx", ["0"]),
            ]))
        }
        if let folder {
            // autonfsmount(8): what has the option "net" is mounted by itself, under /Net and the
            // machine's name, when somebody looks there.
            layout.append((7, [
                ("name", ["\(gatewayName):\(folder)"]), ("dir", ["/Net"]), ("type", ["nfs"]), ("opts", ["rw", "net", "intr"]),
                ("freq", ["0"]), ("passno", ["0"]),
            ]))
        }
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
        guard let message = RemoteCallMessage(call) else { return nil }
        if message.program == Program.portMapper.rawValue && message.procedure == 5 {   // CALLIT
            var forward = XDRReader(message.arguments)
            guard let target = forward.long(), forward.long() != nil, let inner = forward.long(),
                  let arguments = forward.opaque(),
                  case .result(let result) = perform(target, inner, arguments) else { return nil }
            let port = Program(rawValue: target)?.port ?? 0
            return message.reply(0).long(Int(port)).opaque(result).bytes
        }
        switch perform(message.program, message.procedure, message.arguments) {
        case .result(let result): return message.reply(0).raw(result).bytes
        case .unavailable: return message.reply(1).bytes
        case .noSuchProcedure: return message.reply(3).bytes
        case .garbage: return message.reply(4).bytes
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
            let word = Fields(buffer[used...]).long(0)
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

// MARK: - Over TCP

/// Answers RPC records arriving on the NetInfo ports.
final class NetInfoConnection: GuestService {
    private let server: NetInfoServer
    private var pending: [UInt8] = []
    private var send: (@Sendable (Data) -> Void)?

    init(_ server: NetInfoServer) { self.server = server }

    func opened(send: @escaping @Sendable (Data) -> Void, close: @escaping @Sendable () -> Void) { self.send = send }

    func received(_ data: Data) {
        pending += data
        let answers = server.replies(in: &pending)
        if !answers.isEmpty { send?(Data(answers)) }
    }

    func drained() {}
    func closed() { send = nil }
}
