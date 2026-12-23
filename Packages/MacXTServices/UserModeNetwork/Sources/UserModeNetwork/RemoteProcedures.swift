// Sun RPC: the call message, and programs of the application's that the guest calls over UDP.
// From CLEANROOM_II.md, section 4.15.
// Manual: RFC 1057 (Sun RPC; section 8 the messages, 9.2 the UNIX credentials, appendix A the port
//   mapper). Repeated calls are met as MacXT chooses.
import Foundation

/// The head of a call message, and what is behind it.
struct RemoteCallMessage {
    let transaction: UInt32, program: UInt32, version: UInt32, procedure: UInt32
    /// Of the UNIX credentials; "nobody" without them.
    private(set) var user: UInt32 = 0xFFFF_FFFE, group: UInt32 = 0xFFFF_FFFE
    let arguments: ArraySlice<UInt8>

    /// nil: not a call.
    init?(_ bytes: ArraySlice<UInt8>) {
        var message = XDRReader(bytes)
        guard let transaction = message.long(), message.long() == 0, message.long() == 2,
              let program = message.long(), let version = message.long(), let procedure = message.long(),
              let kind = message.long(), let credentials = message.opaque(),
              message.long() != nil, message.opaque() != nil       // verifier
        else { return nil }
        (self.transaction, self.program, self.version, self.procedure) = (transaction, program, version, procedure)
        arguments = message.rest
        var identity = XDRReader(credentials)
        // The time, the machine's name, the user, the group; more groups follow.
        if kind == 1, identity.long() != nil, identity.opaque() != nil, let user = identity.long(), let group = identity.long() {
            (self.user, self.group) = (user, group)
        }
    }

    /// An accepted reply as far as its accept status: 0 is success, and results follow.
    func reply(_ status: Int) -> XDRWriter {
        XDRWriter().long(transaction).long(1).long(0).long(0).long(0).long(status)
    }
}

/// A call to one of the application's programs.
public struct RemoteCall: Sendable {
    public let procedure: UInt32, user: UInt32, group: UInt32
    public let arguments: ArraySlice<UInt8>

    public init(procedure: UInt32, user: UInt32, group: UInt32, arguments: ArraySlice<UInt8>) {
        (self.procedure, self.user, self.group, self.arguments) = (procedure, user, group, arguments)
    }
}

/// A program the application lets the guest call.
public struct RemoteProgram: Sendable {
    public enum Answer: Equatable, Sendable { case result([UInt8]), noSuchProcedure, garbage }

    let number: UInt32, version: UInt32, port: UInt16
    /// Procedures that change something: a call that comes again gets the first answer again.
    let changing: Set<UInt32>
    /// Calls are answered on this queue, so the network goes on however long one takes.
    let queue: DispatchQueue
    public let answer: @Sendable (RemoteCall) -> Answer

    public init(number: UInt32, version: UInt32, port: UInt16, changing: Set<UInt32> = [], queue: DispatchQueue,
                answer: @escaping @Sendable (RemoteCall) -> Answer) {
        (self.number, self.version, self.port, self.changing) = (number, version, port, changing)
        (self.queue, self.answer) = (queue, answer)
    }
}

/// The application's programs. A client that hears nothing for a while calls again, with the
/// very same message: such a call is not carried out again. Used on the network's queue.
final class RemotePrograms: @unchecked Sendable {
    private struct Asked: Hashable {
        let port: UInt16, message: [UInt8]
    }
    static let remembered = 64

    private var programs: [UInt32: RemoteProgram] = [:]
    private var underWay: Set<Asked> = []
    private var answered: [(call: Asked, reply: [UInt8])] = []

    func add(_ program: RemoteProgram) { programs[program.number] = program }

    /// Sees to a datagram that came to `port` of the gateway's, if it is for one of the programs.
    /// `reply` is called once at most, now or later, on `home`.
    func take(_ bytes: ArraySlice<UInt8>, to port: UInt16, from sender: UInt16, home: DispatchQueue,
              reply: @escaping @Sendable ([UInt8]) -> Void) -> Bool {
        guard !programs.isEmpty else { return false }
        let mapper = port == NetInfoServer.portMapperPort
        guard mapper || programs.values.contains(where: { $0.port == port }) else { return false }
        guard let message = RemoteCallMessage(bytes) else { return !mapper }

        if mapper {
            guard message.program == 100_000 else { return false }
            var input = XDRReader(message.arguments)
            guard let program = input.long().flatMap({ programs[$0] }) else { return false }
            switch message.procedure {
            case 3:                                                     // GETPORT, for UDP alone
                _ = input.long()
                reply(message.reply(0).long(input.long() == 17 ? Int(program.port) : 0).bytes)
            case 5:                                                     // CALLIT, silent but for success
                guard input.long() == program.version, let procedure = input.long(), let arguments = input.opaque() else { return true }
                let call = RemoteCall(procedure: procedure, user: message.user, group: message.group, arguments: arguments)
                perform(program, call, Asked(port: sender, message: Array(bytes)), home: home, reply: reply) {
                    if case let .result(result) = $0 { message.reply(0).long(Int(program.port)).opaque(result).bytes } else { nil }
                }
            default: return false
            }
            return true
        }

        guard let program = programs[message.program], program.port == port else { reply(message.reply(1).bytes); return true }
        guard message.version == program.version else {
            reply(message.reply(2).long(program.version).long(program.version).bytes)
            return true
        }
        let call = RemoteCall(procedure: message.procedure, user: message.user, group: message.group, arguments: message.arguments)
        perform(program, call, Asked(port: sender, message: Array(bytes)), home: home, reply: reply) {
            switch $0 {
            case let .result(result): message.reply(0).raw(result).bytes
            case .noSuchProcedure: message.reply(3).bytes
            case .garbage: message.reply(4).bytes
            }
        }
        return true
    }

    private func perform(_ program: RemoteProgram, _ call: RemoteCall, _ asked: Asked, home: DispatchQueue, reply: @escaping @Sendable ([UInt8]) -> Void,
                         words: @escaping @Sendable (RemoteProgram.Answer) -> [UInt8]?) {
        if let earlier = answered.first(where: { $0.call == asked }) { return reply(earlier.reply) }
        guard underWay.insert(asked).inserted else { return }
        let changes = program.changing.contains(call.procedure)
        program.queue.async {
            let bytes = words(program.answer(call))
            home.async { self.finish(asked, bytes, changes: changes, reply) }
        }
    }

    private func finish(_ asked: Asked, _ bytes: [UInt8]?, changes: Bool, _ reply: ([UInt8]) -> Void) {
        underWay.remove(asked)
        guard let bytes else { return }
        if changes {
            if answered.count >= Self.remembered { answered.removeFirst() }
            answered.append((asked, bytes))
        }
        reply(bytes)
    }
}
